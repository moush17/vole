defmodule Vole.Text.Shape do
  @moduledoc false
  # From characters to glyphs and their places, for one run: one font, one script, one direction, one language and one set of features.
  #
  # `plan/5` reads the lookups of a font for such a run, and `shape/2` uses the plan for any number of texts. The glyphs, places and clusters are
  # those of HarfBuzz, for Latin, Greek, Cyrillic, Hebrew, Arabic, Syriac, Chinese, Japanese and Korean, for nine scripts of India (Devanagari, Bengali, Gurmukhi, Gujarati, Odia, Tamil, Telugu, Kannada
  # and Malayalam), and for Thai, Lao, Khmer and Myanmar.
  #
  # The scripts of the Universal Shaping Engine have their shaping too. Real texts of Sinhala, Tibetan and Javanese were compared with HarfBuzz, and random texts of Balinese, Mongolian, N'Ko, Adlam, Ahom, Batak, Bhaiksuki,
  # Brahmi, Buginese, Buhid, Chakma, Cham, Dogra, Duployan, Egyptian hieroglyphs, Elymaic, Grantha, Gunjala Gondi, Hanifi Rohingya, Hanunoo, Kaithi, Kayah Li, Kharoshthi, Khojki, Khudawadi, Lepcha, Limbu, Mahajani, Mandaic, Manichaean, Marchen, Masaram Gondi,
  # Medefaidrin, Meetei Mayek, Miao, Modi, Multani, Newa, Nyiakeng Puachue Hmong, Old Sogdian, Pahawh Hmong, Phags-pa, Psalter Pahlavi, Rejang, Saurashtra, Sharada, Siddham, Sogdian, Soyombo, Sundanese, Syloti Nagri, Tagalog, Tagbanwa, Tai Le,
  # Tai Tham, Tai Viet, Takri, Tifinagh, Tirhuta, Wancho, Yezidi and Zanabazar Square. The others of that engine, such as Chorasmian, Dives Akuru, Kawi, Makasar, Nandinagari, Old Uyghur, Tangsa, Toto and Vithkuqi, follow the same rules, but nobody compared them.
  # A text in another script shows its letters with no shaping of its own. In Syriac, a language such as `"syr-Syrj"` or `"syr-Syrn"` takes the Western or the Eastern letters of a font that has them.
  #
  # A font and a text can come from a stranger. A wrong part of a lookup is left out. The lookups of a font that need too much memory are all left out, and a text that needs
  # too much work shows its glyphs without the rest of the lookups. The log has one line for each.
  import Bitwise
  alias Vole.Font
  alias Vole.Text.{Indic, Khmer, Myanmar, Syllables, Unicode, Universal}

  # The work for one text: steps for each character, and a part for each text. A step is a glyph, a part of a lookup or a rule that a lookup looks at. Lines in Nastaliq Urdu need at most 366, and those of other fonts 25.
  @steps 1024
  @more 500_000
  # How many glyphs lookups can add for each character, for each text and at most, how deep they call each other, and how many glyphs a rule can have.
  # The glyphs over `@few` for each character come from `@more` too. Nastaliq Urdu adds at most 1.24.
  @grow 64
  @more_glyphs 1024
  @most_glyphs 1_000_000
  @few 4
  @deep 16
  @long 64
  # The most parts of a ligature. Without it a font that cuts and joins a ligature again and again doubles them each time.
  @most_parts 255

  @scripts %{Latn: "latn", Grek: "grek", Cyrl: "cyrl", Hebr: "hebr", Arab: "arab", Syrc: "syrc", Hani: "hani", Hira: "kana", Kana: "kana", Bopo: "bopo", Hang: "hang", Thai: "thai", Laoo: "lao "} |> Map.merge(Universal.tags()) |> Map.merge(Khmer.tags()) |> Map.merge(Myanmar.tags())
  # The newest fonts for the scripts of India have names such as "dev3", and take the rules of Vole.Text.Universal.
  @scripts Map.merge(@scripts, Map.new(Indic.tags(), fn {script, [new | _] = tags} -> {script, [String.replace_suffix(new, "2", "3") | tags]} end))
  # The scripts with syllables, and what knows their order.
  @ways for way <- [Indic, Khmer, Myanmar, Universal], {script, _} <- way.tags(), into: %{}, do: {script, way}
  @rtl [:Arab, :Hebr, :Syrc, :Thaa, :Nkoo, :Samr, :Mand, :Adlm, :Rohg, :Khar, :Mani, :Phlp, :Sogd, :Sogo, :Elym, :Chrs, :Yezi, :Ougr, :Gara, :Sidt]
  # The letters of these take a form from the letters beside them.
  @joined [:Arab, :Syrc | Universal.joined()]
  # A language to the name that fonts have for it. Chinese has its own names by script and place.
  @languages ~w(
    aa AFR ab ABK af AFK ak AKA am AMH an ARG ar ARA as ASM av AVR ay AYM az AZE ba BSH be BEL bg BGR bi BIS bm BMB bn BEN bo TIB br BRE bs BOS ca CAT ce CHE ch CHA
    co COS cr CRE cs CSY cu CSL cv CHU cy WEL da DAN de DEU dv DIV dz DZN ee EWE el ELL en ENG eo NTO es ESP et ETI eu EUQ fa FAR ff FUL fi FIN fj FJI fo FOS fr FRA
    fy FRI ga IRI gd GAE gl GAL gn GUA gu GUJ gv MNX ha HAU he IWR hi HIN ho HMO hr HRV ht HAI hu HUN hy HYE0 hz HER ia INA id IND ie ILE ig IBO ii YIM ik IPK in IND
    io IDO is ISL it ITA iu INU iw IWR ja JAN ji JII jv JAV jw JAV ka KAT kg KON0 ki KIK kj KUA kk KAZ kl GRN km KHM kn KAN ko KOR kr KNR ks KSH ku KUR kv KOM kw COR
    ky KIR la LAT lb LTZ lg LUG li LIM ln LIN lo LAO lt LTH lu LUB lv LVI mg MLG mh MAH mi MRI mk MKD ml MAL mn MNG mo MOL mr MAR ms MLY mt MTS my BRM na NAU nb NOR
    nd NDB ne NEP ng NDG nl NLD nn NYN no NOR nr NDB nv NAV ny CHI oc OCI oj OJB om ORO or ORI os OSS pa PAN pi PAL pl PLK ps PAS pt PTG qu QUZ rm RMS rn RUN ro ROM
    ru RUS rw RUA sa SAN sc SRD sd SND se NSM sg SGO sh BOS si SNH sk SKY sl SLV sm SMO sn SNA0 so SML sq SQI sr SRB ss SWZ st SOT su SUN sv SVE sw SWK ta TAM te TEL
    tg TAJ th THA ti TGY tk TKM tl TGL tn TNA to TGN tr TRK ts TSG tt TAT tw TWI ty THT ug UYG uk UKR ur URD uz UZB ve VEN vi VIT vo VOL wa WLN wo WLF xh XHS yi JII
    yo YBA za ZHA zh ZHS zu ZUL
  ) |> Enum.chunk_every(2) |> Map.new(fn [a, b] -> {a, String.pad_trailing(b, 4)} end)
  # And the names that some have after the first one.
  @languages_too %{"aii" => ["SWA ", "SYR "], "amw" => ["SYR "], "bi" => ["CPP "], "cld" => ["SYR "], "dv" => ["DHV "], "ga" => ["IRT "], "ho" => ["CPP "], "ht" => ["CPP "], "hy" => ["HYE "], "id" => ["MLY "], "in" => ["MLY "], "iu" => ["INUK"], "ko" => ["KOH "],
    "ml" => ["MLR "], "mo" => ["ROM "], "nv" => ["ATH "], "sh" => ["HRV ", "SRB "], "syc" => ["SYR "], "syr" => ["SYR "], "tru" => ["TUA ", "SYR "], "tw" => ["AKA "]}

  # ---- The plan

  # The features that are on, in stages. The lookups of a stage run in the order of their numbers.
  @common ~w(abvm blwm ccmp locl mark mkmk rlig calt clig curs dist kern liga rclt)
  # A feature for some letters only has a bit of its own. All others have 1. All letters but the parts of a Korean one have `calt` too.
  @bits %{"isol" => 2, "fina" => 4, "medi" => 8, "init" => 16, "frac" => 32, "numr" => 64, "dnom" => 128, "rtlm" => 256, "ljmo" => 512, "vjmo" => 1024, "tjmo" => 2048, "calt" => 4096, "fin2" => 1 <<< 14, "fin3" => 1 <<< 15, "med2" => 1 <<< 16}
  @all 1 ||| 4096
  # The lookups of these see U+200D as any other glyph: all those for places of marks, and in Arabic most of the others too. The bit says so in a lookup, and no glyph has it.
  @joiners ~w(mark mkmk ccmp locl isol fina fin2 fin3 medi med2 init rlig calt liga clig mset)
  @sees_zwj 1 <<< 13
  # In a Syriac text with U+070F these bits of a glyph say that it is a piece of the line of that mark, that the piece can repeat, and that the character ends a word.
  @piece 1 <<< 24
  @repeats 1 <<< 25
  @ends 1 <<< 26
  # In the scripts with syllables: a lookup that sees U+200C too, and one that joins only glyphs of one syllable.
  @sees_zwnj 1 <<< 20
  @in_syllable 1 <<< 21
  @sees %{zwj: @sees_zwj, zwnj: @sees_zwnj, syllable: @in_syllable}

  @doc """
  The plan for the texts of one run. `font` is that of `Vole.Font.load/1`, `script` a name of `Vole.Text.Unicode.of/1` such as `:Latn`, `direction` `:ltr` or `:rtl`.
  `lang` is a text such as `"de"` or `"zh-Hant"`, or `nil`. `features` is a list of names: `"tnum"` switches one on, `{"liga", false}` off, and `{"salt", 2}` takes the second choice.
  """
  def plan(font, script, direction, lang \\ nil, features \\ []) when is_atom(script) and direction in [:ltr, :rtl] and (lang == nil or is_binary(lang)) do
    own = Map.new(features, fn
      <<_::binary-4>> = tag -> {tag, 1}
      {<<_::binary-4>> = tag, on} when is_boolean(on) -> {tag, if(on, do: 1, else: 0)}
      {<<_::binary-4>> = tag, n} when is_integer(n) and n >= 0 -> {tag, n}
      other -> raise ArgumentError, "a feature is a name of four letters, or {name, true | false | number}, not #{inspect(other)}"
    end)
    try do
      Process.put({__MODULE__, :store}, font.store)
      tables(font, script, direction, language(lang), own)
    catch
      {:wrong, why} -> :logger.warning("#{font.name} shows its letters without its lookups, because they #{why}"); tables(%{font | tables: %{}}, script, direction, [], own)
    after
      Font.counted()
      Process.delete({__MODULE__, :store})
    end
    |> Map.merge(%{direction: direction, script: script, native: if(script in @rtl, do: :rtl, else: :ltr), space: font.cmap[0x20], classes: font.class != %{}, wide: tuple_size(font.advances)})
    |> then(&Map.merge(font, &1))
  end

  # The tables that a script takes when the font has none for it.
  @others ["DFLT", "dflt", "latn"]
  @doc false
  def script?(script), do: is_map_key(@scripts, script)
  # Do the letters of a syllable stand below and over each other in this script, so that no caret can stand in what the font joined? Those of an alphabet stand beside each other.
  @beside [:Tfng, :Vith | @joined]
  @doc false
  def syllables?(script), do: is_map_key(@ways, script) and script not in @beside
  # Does each mark of this script have a key of its own?
  @doc false
  def signs?(script), do: is_map_key(@ways, script)
  # One name for all scripts that have the same plan in this font. Those with no name here have the rules for `DFLT`, and only the direction of their letters differs.
  # A script of Vole.Text.Universal has them too when the font has no table for it. When `GSUB` has no rules for all scripts, only the order of the syllables is left, and the first script with no table stands for all.
  @universal Universal.tags()
  @doc false
  def same(font, script) when is_map_key(@universal, script) do
    {sub, pos} = {scripts(font.tables["GSUB"]), scripts(font.tables["GPOS"])}
    own? = fn script -> Enum.any?(@universal[script], &(is_map_key(sub, &1) or is_map_key(pos, &1))) end
    cond do
      own?.(script) -> script
      tag = Enum.find(@others, &is_map_key(sub, &1)) -> if(tag == "dflt", do: script, else: plain(script))
      true -> Enum.find(Map.keys(@universal), &((&1 in @rtl) == (script in @rtl) and not own?.(&1)))
    end
  end
  def same(_, script) when is_map_key(@scripts, script), do: script
  def same(_, script), do: plain(script)
  defp plain(script), do: if(script in @rtl, do: :Thaa, else: :Zyyy)
  defp scripts(<<1::16, _::16, o::16, _::binary>> = b) when o + 2 <= byte_size(b) do
    <<_::binary-size(^o), n::16, list::binary>> = b
    for <<tag::binary-4, _::16 <- binary_part(list, 0, min(n * 6, byte_size(list)))>>, into: %{}, do: {tag, true}
  end
  defp scripts(_), do: %{}

  defp language(nil), do: []
  defp language(lang) do
    case lang |> String.downcase() |> String.split(["-", "_"]) do
      ["zh" | more] ->
        cond do
          "hans" in more -> ["ZHS "]
          "mo" in more -> ["ZHTM", "ZHH "]
          "hk" in more -> ["ZHH "]
          "tw" in more or "hant" in more -> ["ZHT "]
          true -> ["ZHS "]
        end
      # The three kinds of Syriac letters are scripts of their own in ISO 15924, and languages in a font.
      [_ | more] when hd(more) in ["syre", "syrj", "syrn"] -> [String.upcase(hd(more))]
      [two | _] -> List.wrap(@languages[two]) ++ Map.get(@languages_too, two, [])
    end
  end

  defp tables(font, script, direction, language, own) do
    tags = @scripts |> Map.get(script, "DFLT") |> List.wrap()
    first = if direction == :rtl, do: ~w(rtla rtlm), else: ~w(ltra ltrm)
    {gsub, gpos} = {head(font, "GSUB", tags, language), head(font, "GPOS", tags, language)}
    found = Map.merge(gsub.features, gpos.features)
    rest = @common ++ for({tag, n} <- own, n > 0, do: tag)
    first = ["rvrn"] ++ first ++ ~w(frac numr dnom)
    # A font that has only rules for all scripts gets no order of syllables. Khmer has it in all fonts.
    way = if gsub.script not in ["DFLT", "latn", "mymr"] or script == :Khmr, do: @ways[script]
    way = if way == Indic and gsub.script != nil and String.ends_with?(gsub.script, "3"), do: Universal, else: way
    # Syriac has the way of Arabic, but not in a font that has only rules for all scripts.
    arabic = script == :Arab or (script == :Syrc and gsub.script != "DFLT")
    stretch = script == :Syrc and arabic and is_map_key(found, "stch") and own["stch"] != 0
    stages = if way do
      [["rvrn"], tl(first)] ++ way.stages(rest)
    else if arabic do
      # A font with no rclt has one more stop before liga.
      last = if found["rclt"], do: [["calt" | rest]], else: [["calt"], rest]
      if script == :Arab do
        [first ++ ~w(ccmp locl), ["isol"], ["fina"], ["medi"], ["init"], ["rlig"]] ++ last
      else
        [["rvrn"], tl(first) ++ ["stch"]] ++ if(stretch, do: [:pieces], else: []) ++ [~w(ccmp locl), ["isol"], ["fina"], ["fin2"], ["fin3"], ["medi"], ["med2"], ["init"], ["rlig"]] ++ List.update_at(last, -1, &["mset" | &1])
      end
    else
      [["rvrn"], tl(first) ++ rest ++ if(script == :Hang, do: ~w(ljmo vjmo tjmo), else: [])]
    end end
    stages = stages |> Enum.map_reduce(MapSet.new(for {tag, 0} <- own, do: tag), fn
      step, seen when is_atom(step) -> {step, seen}
      tags, seen -> {Enum.reject(tags, &(&1 in seen)), MapSet.union(seen, MapSet.new(tags))}
    end) |> elem(0)
    # The rules for places of a Hebrew text are right only when they are for Hebrew.
    use_gpos = gpos.table != nil and (script != :Hebr or gpos.script == "hebr")
    {sub, subs} = lookups(font, gsub, :sub, stages, own, way)
    {pos, poss} = if use_gpos, do: lookups(font, gpos, :pos, [List.flatten(Enum.reject(stages, &is_atom/1))], own, way), else: {[], %{}}
    kern_table = if own["kern"] != 0 and not (use_gpos and Map.has_key?(gpos.features, "kern")), do: kern(font.tables["kern"], direction), else: []
    has = &Map.has_key?(found, &1)
    %{sub: sub, subs: subs, pos: pos ++ kern_table, poss: poss, mark: has.("mark"), fraction: has.("frac") or (has.("numr") and has.("dnom")),
      # Marks of a font with no rules for places stand over the letter before them.
      back: way not in [Indic, Khmer] and not use_gpos and kern_table == [],
      # The order of the syllables of some scripts, whether marks keep their width, and whether they lose it before the places and not after them.
      arabic: arabic, stretch: stretch, way: way, order: way && way.plan(script, gsub.script, font.cmap, has), forms: way && {Map.take(gsub.features, for(tag <- ~w(rphf pref blwf pstf vatu), own[tag] != 0, do: tag)), zero_context?(script, gsub.script)}, wide_marks: script == :Hang or way != nil, early: way in [Myanmar, Universal]}
  end

  defp zero_context?(script, tag), do: script != :Mlym and tag != nil and String.ends_with?(tag, "2")
  # Does a lookup of these features change all these glyphs? With `zero` a rule that looks at glyphs around them does not count.
  # A wrong font can name a lookup thousands of times, so each lookup, part and rule is a step of the work for the text.
  defp would?(%{subs: subs, forms: {features, zero}} = f, tags, [g | rest]) do
    Enum.any?(tags, fn tag -> Enum.any?(Map.get(features, tag, []), fn l ->
      spend(f, 1)
      {by, _, _, _, tables} = subs[l]
      Enum.any?(Map.get(by, g, []), fn {i, e} ->
        spend(f, 1)
        case elem(tables, i) do
          {:ligature} -> Enum.any?(e, fn {parts, _} -> spend(f, 1); parts == rest end)
          {:context, _, classes, _, rules} -> Enum.any?(Map.get(rules, e, []), fn {back, input, ahead, _} -> spend(f, 1); (not zero or (back == [] and ahead == [])) and fits?(input, classes, rest) end)
          {:reverse, _, _} -> false
          _ -> rest == []
        end
      end)
    end) end)
  end
  defp fits?([], _, []), do: true
  defp fits?([t | more], map, [g | rest]), do: hit?(t, map, g) and fits?(more, map, rest)
  defp fits?(_, _, _), do: false

  # A table with its script, and the features of that script and language: name => numbers of lookups. `must` has those of the feature that is always on.
  @empty %{table: nil, script: nil, features: %{}, must: []}
  defp head(font, name, tags, language) do
    case font.tables[name] do
      nil -> @empty
      <<1::16, minor::16, scripts::16, features::16, lookups::16, r::binary>> = b ->
        try do
          {tag, script} = pick(b, scripts, tags ++ @others) || {nil, nil}
          langs = script && (<<default::16, _::binary>> = script; pick(script, 2, language ++ ["dflt"]) || (default > 0 && {nil, from(script, default)}))
          if langs do
            <<_::16, must::16, n::16, list::binary-size(n)-unit(16), _::binary>> = elem(langs, 1)
            all = from(b, features)
            others = if minor > 0, do: others(b, r, font.at), else: %{}
            one = fn i -> <<tag::binary-4, o::16>> = binary_part(all, 2 + i * 6, 6); <<_::16, n::16, l::binary-size(n)-unit(16), _::binary>> = others[i] || from(all, o); {tag, u16s(l)} end
            # The first one of a name counts.
            %{table: from(b, lookups), script: tag, features: list |> u16s() |> Enum.map(one) |> Enum.reverse() |> Map.new(), must: if(must == 0xFFFF, do: [], else: [one.(must)])}
          else
            %{@empty | table: b, script: tag}
          end
        rescue
          _ -> :logger.warning("#{font.name} has a table #{name} that is wrong or cut off, so its text shows without it"); @empty
        end
      _ -> :logger.warning("#{font.name} has a table #{name} that Vole can not read"); @empty
    end
  end
  # The features that are others at this place of the axes: a map from the number of a feature to its table. The first set of conditions that is true counts.
  defp others(_, <<0::32, _::binary>>, _), do: %{}
  defp others(b, <<o::32, _::binary>>, at) do
    <<1::16, _::16, n::32, list::binary-size(n)-unit(64), _::binary>> = b = from(b, o)
    count(n)
    Enum.find_value(for(<<set::32, new::32 <- list>>, do: {set, new}), %{}, fn {set, new} ->
      if set == 0 or all?(from(b, set), at) do
        <<1::16, _::16, n::16, list::binary-size(n)-unit(48), _::binary>> = b = from(b, new)
        for <<i::16, o::32 <- list>>, into: %{}, do: {i, from(b, o)}
      end
    end)
  end
  defp all?(<<n::16, list::binary-size(n)-unit(32), _::binary>> = b, at) do
    count(n)
    Enum.all?(for(<<o::32 <- list>>, do: from(b, o)), fn
      <<1::16, axis::16, least::16-signed, most::16-signed, _::binary>> -> (if axis < tuple_size(at), do: elem(at, axis), else: 0) in least..most//1
      _ -> false
    end)
  end
  # The first of these names in a list of names with offsets.
  defp pick(b, o, tags) do
    <<n::16, list::binary-size(n)-unit(48), _::binary>> = from(b, o)
    all = for <<tag::binary-4, o::16 <- list>>, into: %{}, do: {tag, o}
    base = if o == 2, do: b, else: from(b, o)
    Enum.find_value(tags, fn tag -> all[tag] && {tag, from(base, all[tag])} end)
  end

  # The lookups of the stages as {lookup, bits of the glyphs, number of the choice}, and all lookups that they use, by number.
  # A lookup is {glyph => its parts, flags, set of marks, true when it runs from the end, tables of the parts}.
  # A script with syllables has bits of its own, and says what a feature sees. The `@joiners` count for the others, and for all places.
  defp lookups(_, %{table: nil}, _, stages, _, _), do: {Enum.filter(stages, &is_atom/1), %{}}
  defp lookups(font, head, kind, stages, own, way) do
    sees = if way && kind == :sub, do: way.sees()
    bits = if way, do: Map.merge(@bits, way.bits()), else: @bits
    flags = fn tag -> if sees, do: sees |> Map.get(tag, []) |> Enum.reduce(0, &(@sees[&1] ||| &2)), else: (if tag in @joiners, do: @sees_zwj, else: 0) end
    must = for {tag, list} <- head.must, l <- list, do: {Enum.find_index(stages, &(is_list(&1) and tag in &1)) || 0, {l, 1, 1}}
    wanted = for {tags, i} <- Enum.with_index(stages) do if is_atom(tags), do: [tags], else: (
      own = for tag <- tags, l <- Map.get(head.features, tag, []), do: {l, if(is_map_key(own, tag), do: 1, else: Map.get(bits, tag, 1)) ||| flags.(tag), Map.get(own, tag, 1)}
      for({^i, one} <- must, do: one) ++ own
      |> Enum.group_by(&elem(&1, 0)) |> Enum.sort()
      |> Enum.map(fn {l, all} -> {l, Enum.reduce(all, 0, &(elem(&1, 1) ||| &2)), all |> Enum.map(&elem(&1, 2)) |> Enum.max()} end))
    end |> Enum.concat()
    all = collect(for({l, _, _} <- wanted, do: l), font, head.table, kind, %{})
    {Enum.flat_map(wanted, fn {l, bits, n} -> if elem(all[l], 0) != %{}, do: [{all[l], bits, n}], else: []; step -> [step] end), all}
  end
  defp collect([], _, _, _, all), do: all
  defp collect([l | rest], font, b, kind, all) when is_map_key(all, l), do: collect(rest, font, b, kind, all)
  defp collect([l | rest], font, b, kind, all) do
    {one, calls} = lookup(b, l, kind, font.sets)
    collect(calls ++ rest, font, b, kind, Map.put(all, l, one))
  end

  defp lookup(b, l, kind, sets) do
    <<n::16, list::binary-size(n)-unit(16), _::binary>> = b
    s = from(b, :binary.decode_unsigned(binary_part(list, l * 2, 2)))
    <<type::16, flag::16, n::16, list::binary-size(n)-unit(16), more::binary>> = s
    set = if (flag &&& 16) != 0, do: (<<i::16, _::binary>> = more; if(i < tuple_size(sets), do: elem(sets, i), else: %{}))
    parts = for o <- u16s(list), one <- part(kind, type, s, o), do: one
    by = parts |> Enum.with_index() |> Enum.reverse()
         |> Enum.reduce(%{}, fn {{entries, _, _}, i}, by -> Enum.reduce(entries, by, fn {g, e}, by -> Map.update(by, g, [{i, e}], &[{i, e} | &1]) end) end)
    {{by, flag, set, kind == :sub and match?([{_, :reverse, _} | _], Enum.map(parts, fn {_, t, c} -> {0, elem(t, 0), c} end)), parts |> Enum.map(&elem(&1, 1)) |> List.to_tuple()},
     Enum.flat_map(parts, &elem(&1, 2))}
  rescue
    _ -> {{%{}, 0, nil, false, {}}, []}
  end
  defp part(kind, type, s, o) do
    s = from(s, o)
    {type, s} = if type == if(kind == :sub, do: 7, else: 9), do: (<<1::16, type::16, o::32, _::binary>> = s; {type, from(s, o)}), else: {type, s}
    # {entries, table, lookups that it calls}. An entry is {glyph, what the part does with it}, and the table has what the entries share.
    case read(kind, type, s) do
      {entries, table} -> [{entries, table, []}]
      three -> [three]
    end
  rescue
    _ -> []
  end

  defp from(b, o), do: binary_part(b, o, byte_size(b) - o)
  defp count(n), do: Font.count(n)
  defp u16s(b), do: (count(div(byte_size(b), 2)); for(<<v::16 <- b>>, do: v))
  defp u16s(b, o, n), do: u16s(binary_part(b, o, n * 2))
  # A list with its number of entries before it.
  defp list(b, o), do: (<<_::binary-size(^o), n::16, l::binary-size(n)-unit(16), _::binary>> = b; u16s(l))
  # The number in the head counts first, because a table that is wrong at its end takes as long as a good one. A good one has at least so many glyphs.
  defp coverage(b, o), do: counted(b, o, 2, &Font.coverage/2)
  defp classes(b, o), do: counted(b, o, if(match?(<<_::binary-size(^o), 1::16, _::binary>>, b), do: 4, else: 2), &Font.classes/2)
  defp counted(b, 0, _, read), do: read.(b, 0)
  defp counted(b, o, at, read) do
    <<n::16>> = binary_part(b, o + at, 2)
    count(n)
    all = read.(b, o)
    # A map has fewer when groups share a glyph. The number in the head stays the least that it costs.
    count(max(Enum.count(all) - n, 0))
    all
  end
  # Entries for the glyphs of a coverage table, by their index. `nil` is no entry.
  defp entries(b, o, n, fun), do: for({g, i} <- coverage(b, o), i < n, e = fun.(i), do: {g, e})

  defp read(:sub, 1, <<1::16, o::16, d::16, _::binary>> = s), do: {for({g, _} <- coverage(s, o), do: {g, g + d &&& 0xFFFF}), {:one}}
  defp read(:sub, 1, <<2::16, o::16, _::binary>> = s), do: (t = List.to_tuple(list(s, 4)); {entries(s, o, tuple_size(t), &elem(t, &1)), {:one}})
  defp read(:sub, type, <<1::16, o::16, _::binary>> = s) when type in [2, 3, 4] do
    t = List.to_tuple(list(s, 4))
    {entries(s, o, tuple_size(t), fn i ->
      s = from(s, elem(t, i))
      case type do
        2 -> list(s, 0)
        3 -> List.to_tuple(list(s, 0))
        # The first glyph of a ligature is not in its list.
        4 -> for o <- list(s, 0), <<new::16, n::16, l::binary>> = from(s, o), n in 1..@long, do: {u16s(l, 0, n - 1), new}
      end
    end), {elem({:many, :choice, :ligature}, type - 2)}}
  end
  defp read(:sub, 5, s), do: context(false, s)
  defp read(:sub, 6, s), do: context(true, s)
  defp read(:sub, 8, <<1::16, o::16, r::binary>> = s) do
    {back, r} = covers(s, r)
    {ahead, r} = covers(s, r)
    t = List.to_tuple(list(r, 0))
    {entries(s, o, tuple_size(t), &elem(t, &1)), {:reverse, back, ahead}}
  end
  defp read(:pos, 1, <<1::16, o::16, f::16, _::binary>> = s), do: (v = varied(s, 6, f); {for({g, _} <- coverage(s, o), do: {g, v}), {:add}})
  defp read(:pos, 1, <<2::16, o::16, f::16, n::16, _::binary>> = s), do: {entries(s, o, n, &{varied(s, 8 + &1 * size(f), f)}) |> Enum.map(fn {g, {v}} -> {g, v} end), {:add}}
  defp read(:pos, 2, <<1::16, o::16, f1::16, f2::16, _::binary>> = s) do
    t = List.to_tuple(list(s, 8))
    w = 2 + size(f1) + size(f2)
    pairs = for o <- t |> Tuple.to_list() |> Enum.uniq(), into: %{} do
      <<n::16, l::binary>> = p = from(s, o)
      true = byte_size(l) >= n * w
      count(n)
      {o, for(k <- 0..(n - 1)//1, <<g::16>> = binary_part(l, k * w, 2), into: %{}, do: {g, {varied(p, 4 + k * w, f1), varied(p, 4 + k * w + size(f1), f2)}})}
    end
    {entries(s, o, tuple_size(t), &elem(t, &1)), {:pair, pairs, f2 != 0}}
  end
  defp read(:pos, 2, <<2::16, o::16, f1::16, f2::16, c1::16, c2::16, n1::16, n2::16, r::binary>> = s) do
    # The grid stays as bytes, and only this check makes sure that all of it is there.
    w = size(f1) + size(f2)
    grid = binary_part(r, 0, n1 * n2 * w)
    count(n1)
    # At a place of the axes the grid is made again, with each number at that place.
    {f1, f2, w, grid} = if Process.get({__MODULE__, :store}) && ((f1 ||| f2) &&& 0x70) != 0 do
      count(n1 * n2)
      grid = for i <- 0..(n1 * n2 - 1)//1, {f, o} <- [{f1, 0}, {f2, size(f1)}], f != 0, into: <<>>, do: ({x, y, d} = varied(s, 16 + i * w + o, f) || {0, 0, 0}; <<x::16, y::16, d::16>>)
      {f1, f2} = {min(f1, 1) * 7, min(f2, 1) * 7}
      {f1, f2, size(f1) + size(f2), grid}
    else
      {f1, f2, w, grid}
    end
    a = classes(s, c1)
    {for({g, _} <- coverage(s, o), c = Map.get(a, g, 0), c < n1, do: {g, c * n2 * w}), {:grid, classes(s, c2), n2, w, f1, f2, grid}}
  end
  defp read(:pos, 3, <<1::16, o::16, n::16, l::binary>> = s) do
    all = entries(s, o, n, fn i -> <<a::16, b::16>> = binary_part(l, i * 4, 4); {anchor(s, a), anchor(s, b)} end)
    {for({g, {{_, _} = a, _}} <- all, do: {g, a}), {:cursive, for({g, {_, {_, _} = b}} <- all, into: %{}, do: {g, b})}}
  end
  defp read(:pos, type, <<1::16, mo::16, bo::16, nc::16, ma::16, ba::16, _::binary>> = s) when type in [4, 5, 6] do
    <<marks::16, _::binary>> = m = from(s, ma)
    <<bases::16, _::binary>> = b = from(s, ba)
    row = fn t, k -> t |> u16s(2 + k * nc * 2, nc) |> Enum.map(&anchor(t, &1)) |> List.to_tuple() end
    rows = entries(s, bo, bases, fn i ->
      if type == 5, do: (l = from(b, hd(u16s(b, 2 + 2 * i, 1))); <<n::16, _::binary>> = l; count(n); List.to_tuple(for(k <- 0..(n - 1)//1, do: row.(l, k)))), else: row.(b, i)
    end)
    # A mark with no place of its own stands at 0, 0.
    {entries(s, mo, marks, fn i -> [class, o] = u16s(m, 2 + 4 * i, 2); class < nc && {class, anchor(m, o) || {0, 0}} end), {elem({:base, :ligature_mark, :mark}, type - 4), Map.new(rows)}}
  end
  defp read(:pos, 7, s), do: context(false, s)
  defp read(:pos, 8, s), do: context(true, s)

  # A rule is {glyphs before, from the nearest one, glyphs of the rule after the first one, glyphs after it, [{which glyph, lookup}]}. A glyph is a number, or a class in the
  # map that all rules share, or a set.
  defp context(chain, <<3::16, r::binary>> = s) do
    {back, input, ahead, r} = if chain do
      {back, r} = covers(s, r); {input, r} = covers(s, r); {ahead, r} = covers(s, r)
      {back, input, ahead, r}
    else
      <<n::16, m::16, l::binary-size(n)-unit(16), r::binary>> = r
      {[], elem(covers(s, <<n::16, l::binary>>), 0), [], <<m::16, r::binary>>}
    end
    true = length(input) in 1..@long
    calls = calls(r)
    {for({g, _} <- hd(input), do: {g, 0}), {:context, nil, nil, nil, %{0 => [{back, tl(input), ahead, calls}]}}, Enum.map(calls, &elem(&1, 1))}
  end
  defp context(chain, <<format::16, o::16, r::binary>> = s) when format in [1, 2] do
    {b, i, a, at} = case {format, chain, r} do
      {1, _, _} -> {nil, nil, nil, 4}
      {2, false, <<i::16, _::binary>>} -> {nil, classes(s, i), nil, 6}
      {2, true, <<b::16, i::16, a::16, _::binary>>} -> {classes(s, b), classes(s, i), classes(s, a), 10}
    end
    rules = for {o, k} <- s |> list(at) |> Enum.with_index(), o > 0, into: %{}, do: (set = from(s, o); {k, for(o <- list(set, 0), rule = rule(chain, from(set, o)), do: rule)})
    entries = for {g, n} <- coverage(s, o), k = if(i, do: Map.get(i, g, 0), else: n), is_map_key(rules, k), do: {g, k}
    {entries, {:context, b, i, a, rules}, for({_, list} <- rules, {_, _, _, calls} <- list, {_, l} <- calls, uniq: true, do: l)}
  end
  defp rule(true, r) do
    <<before::16, back::binary-size(before)-unit(16), n::16, r::binary>> = r
    if n in 1..@long do
      <<input::binary-size(^n - 1)-unit(16), later::16, ahead::binary-size(later)-unit(16), r::binary>> = r
      {u16s(back), u16s(input), u16s(ahead), calls(r)}
    end
  end
  defp rule(false, <<n::16, m::16, r::binary>>) do
    if n in 1..@long do
      <<input::binary-size(^n - 1)-unit(16), r::binary>> = r
      {[], u16s(input), [], calls(<<m::16, r::binary>>)}
    end
  end
  defp calls(<<n::16, l::binary-size(n)-unit(32), _::binary>>), do: (count(n); for(<<i::16, l::16 <- l>>, do: {i, l}))
  defp covers(s, <<n::16, l::binary-size(n)-unit(16), r::binary>>), do: {for(o <- u16s(l), do: Map.new(coverage(s, o))), r}

  # A value is {x, y, width}, or nil when it changes nothing. The heights of vertical text and the numbers for single sizes in pixels are not read.
  defp size(f), do: 2 * Enum.count(0..7, &((f >>> &1 &&& 1) == 1))
  defp value(_, _, 0), do: nil
  defp value(b, o, 4), do: (<<_::binary-size(^o), w::16-signed, _::binary>> = b; if(w != 0, do: {0, 0, w}))
  defp value(b, o, f) do
    all = for <<v::16-signed <- binary_part(b, o, size(f))>>, do: v
    {v, _} = Enum.map_reduce([1, 2, 4], all, fn bit, all -> if (f &&& bit) != 0, do: {hd(all), tl(all)}, else: {0, all} end)
    if v != [0, 0, 0], do: List.to_tuple(v)
  end
  # A value at the place of the font's axes. The offsets of its changes stand behind its numbers and count from the start of `b`.
  defp varied(b, o, f) do
    v = value(b, o, f)
    if (f &&& 0x70) != 0 and Process.get({__MODULE__, :store}) != nil do
      changes = binary_part(b, o + size(f &&& 15), size(f &&& 0xF0))
      {x, y, w} = v || {0, 0, 0}
      {[dx, dy, dw], _} = Enum.map_reduce([16, 32, 64], changes, fn bit, r -> if (f &&& bit) != 0, do: {round(change(b, r)), from(r, 2)}, else: {0, r} end)
      if {x + dx, y + dy, w + dw} != {0, 0, 0}, do: {x + dx, y + dy, w + dw}
    else
      v
    end
  end
  defp change(b, r), do: Font.change(Process.get({__MODULE__, :store}), b, r)
  # An anchor of a font at a place of its axes has parts of a unit. Only the way between two of them is rounded, as in HarfBuzz.
  defp anchor(_, 0), do: nil
  defp anchor(b, o) do
    case from(b, o) do
      <<3::16, x::16-signed, y::16-signed, r::binary>> = s -> {x + change(s, r), y + change(s, from(r, 2))}
      <<_::16, x::16-signed, y::16-signed, _::binary>> -> {x, y}
    end
  end

  # The old table for pairs, as lookups. HarfBuzz gives each of the two letters one half. It looks from left to right, and the letters of a run from right to left stand the other way.
  # shortcut: only for horizontal text.
  defp kern(nil, _), do: []
  defp kern(b, direction) do
    subs = case b do
      <<0::16, n::16, r::binary>> -> old(r, n, 6)
      <<1::16, 0::16, n::32, r::binary>> -> old(r, n, 8)
    end
    for pairs <- subs, pairs != [] do
      # As a lookup, a table with one pair takes near 400 bytes.
      count(10)
      by = Enum.reduce(pairs, %{}, fn {l, r, v}, by ->
        {a, b} = {v >>> 1, v - (v >>> 1)}
        {first, second, value} = if direction == :rtl, do: {r, l, {{b, 0, b}, {0, 0, a}}}, else: {l, r, {{0, 0, a}, {b, 0, b}}}
        Map.update(by, first, %{second => value}, &Map.put(&1, second, value))
      end)
      {{Map.new(by, fn {g, _} -> {g, [{0, g}]} end), 8, nil, false, {{:pair, by, false}}}, 1, 1}
    end
  rescue
    _ -> []
  end
  defp old(_, 0, _), do: []
  defp old(r, n, 6) do
    count(1)
    <<_::16, size::16, format, cover, body::binary>> = r
    if((cover &&& 7) == 1, do: pairs(format, body, 6), else: []) ++ if(n > 1, do: old(from(r, size), n - 1, 6), else: [])
  end
  defp old(r, n, 8) do
    count(1)
    <<size::32, cover, format, _::16, body::binary>> = r
    if((cover &&& 0xE0) == 0, do: pairs(format, body, 8), else: []) ++ if(n > 1, do: old(from(r, size), n - 1, 8), else: [])
  end
  defp pairs(0, <<n::16, _::48, l::binary>>, _), do: (count(n); [for(<<a::16, b::16, v::16-signed <- binary_part(l, 0, min(n * 6, div(byte_size(l), 6) * 6))>>, v != 0, do: {a, b, v})])
  # Two lists of glyphs, each with the part of a place in the grid. The places count from the head of the table, `head` bytes before `b`.
  # shortcut: a second glyph that is not in the list has no value. HarfBuzz takes the first column for it, which fonts keep at 0.
  defp pairs(2, <<_::16, left::16, right::16, grid::16, _::binary>> = b, head) do
    [left, right] = for o <- [left, right], do: (<<first::16, _::binary>> = l = from(b, o - head); l |> list(2) |> Enum.with_index(first))
    count(length(left) * length(right))
    [for({l, a} <- left, {r, b2} <- right, l + r >= grid, <<v::16-signed>> <- [at_most(b, l + r - head)], v != 0, do: {a, b2, v})]
  end
  defp pairs(_, _, _), do: []
  defp at_most(b, o), do: if(o + 2 <= byte_size(b), do: binary_part(b, o, 2))

  # ---- A text

  # What a glyph remembers in one number: its class in the low 24 bits (as `class` of Vole.Font.load/1), then these bits, then the kind of a space.
  @ignorable 1 <<< 24
  @zwnj 1 <<< 25
  @zwj 1 <<< 26
  @hidden 1 <<< 27
  @multiplied 1 <<< 28
  @mark 1 <<< 29
  @ligated 1 <<< 30
  # A lookup changed it. Only Vole.Text.Universal asks for this, and takes it away.
  @changed 1 <<< 31
  @kept 0x1F <<< 32 ||| @multiplied ||| @ligated
  # A space that the font does not have: 1 to 16 are parts of the size of the text, and the others are 4/18, a digit, a point and half a space.
  @spaces %{0xA0 => 0, 0x2000 => 2, 0x2001 => 1, 0x2002 => 2, 0x2003 => 1, 0x2004 => 3, 0x2005 => 4, 0x2006 => 6, 0x2007 => 18, 0x2008 => 19, 0x2009 => 5, 0x200A => 16, 0x202F => 20, 0x205F => 17, 0x3000 => 1}

  @doc """
  The glyphs of a text, a list of characters, from left to right: `{glyph, cluster, width, x, y}` in the units of the font. `x` and `y` move the picture of the glyph and not the next one.
  `cluster` is the place of the first character that the glyph stands for. Characters with one number belong together, such as a letter with its marks or the letters of a ligature.
  """
  def shape(plan, chars) when is_list(chars), do: elem(shape(plan, chars, @more), 0)

  @doc false
  def more, do: @more
  # The words of one text share `more`, the work over that for each character. Gives `{glyphs, how much of it they took, did a limit stop them}`.
  # Glyphs that no limit stopped are the same for each `more` that is as large as what they took.
  @doc false
  def shape(plan, chars, more) do
    n = length(chars)
    # The steps that are left, the glyphs that are left to add, the number of the last ligature, and 1 when a letter can have a height that is not 0.
    counts = :atomics.new(4, [])
    {steps, glyphs} = {n * @steps + more, Enum.min([n * @grow + @more_glyphs, @most_glyphs, n * @few + more])}
    :atomics.put(counts, 1, steps)
    :atomics.put(counts, 2, glyphs)
    out = shaped(Map.put(plan, :counts, counts), chars)
    {steps_left, glyphs_left} = {:atomics.get(counts, 1), :atomics.get(counts, 2)}
    {out, max(steps - steps_left - n * @steps, 0) + max(glyphs - glyphs_left - n * @few, 0), steps_left < 0 or glyphs_left < 0}
  end
  defp shaped(plan, chars) do
    if plan.direction == :ltr and plan.native == :ltr and plan.way == nil and simple?(chars, plan.cmap) do
      chars |> plain(0, plan, if(plan.classes, do: 0, else: 1)) |> run(plan) |> finish(plan, :ltr)
    else
      native = if plan.native == :rtl and plan.direction == :ltr and digits?(chars), do: :ltr, else: plan.native
      items = items(chars, plan)
      n = length(chars)
      items = if native == plan.direction, do: items, else: turn(items, n)
      items = if plan.script == :Hang, do: syllables(items, [], 0, plan), else: items
      items = if plan.way, do: Syllables.apart(items), else: items
      items = if plan.script in [:Thai, :Laoo], do: sara_am(items, []), else: items
      items = items |> normal(if(plan.way, do: Map.put(plan, :marks, Enum.any?(Enum.drop(items, 1), &((elem(&1, 2) &&& @mark) != 0))), else: plan), []) |> fraction(plan, native)
      items = if plan.script in @joined, do: join(items), else: items
      items = if plan.script == :Syrc, do: items |> alaph(nil) |> word_ends(plan), else: items
      items = if plan.script == :Mong, do: Universal.selectors(items), else: items
      glyphs = if plan.way, do: Enum.map(items, &Tuple.insert_at(glyph(&1, plan), 6, plan.way.part(character(elem(&1, 0))))), else: Enum.map(items, &glyph(&1, plan))
      out = glyphs |> run(plan) |> finish(plan, native)
      if native == plan.direction, do: out, else: turn_back(out, n, native)
    end
  end

  # Most text: no marks, nothing that has no picture, and the font has all of it.
  defguardp simple(c) when c in 0x20..0x7E or c in 0xA1..0xAC or c in 0xAE..0x2FF or c in 0x370..0x482 or c in 0x48A..0x58A or c in 0x1E00..0x1FFF or c in 0x2010..0x2027 or c in 0x2030..0x2043 or
                           c in 0x20A0..0x20CF or c in 0x3000..0x3029 or c in 0x3041..0x3096 or c in 0x309B..0x9FFF or c in 0xAC00..0xD7A3
  defp simple?([c | rest], cmap) when simple(c), do: is_map_key(cmap, c) and simple?(rest, cmap)
  defp simple?([], _), do: true
  defp simple?(_, _), do: false
  defp plain([], _, _, _), do: []
  defp plain([c | rest], i, f, none) do
    g = :erlang.map_get(c, f.cmap)
    [{g, i, (case f.class do %{^g => k} -> k; _ -> none end), 0, 0, @all} | plain(rest, i + 1, f, none)]
  end

  # The vowel AM of Thai and Lao is a circle over the letter before it, under its other marks, and the vowel AA. All of it belongs to that letter.
  # After `hb-ot-shaper-thai.cc` of HarfBuzz, whose license is in registry/HARFBUZZ-LICENSE.txt.
  defguardp above(c) when c in [0xE31, 0xE3B, 0xEB1, 0xEBB] or c in 0xE34..0xE37 or c in 0xE47..0xE4E or c in 0xEB4..0xEB7 or c in 0xEC7..0xECE
  defp sara_am([{am, old, _, _, _, bits} = one | rest], out) when am in [0xE33, 0xEB3] do
    {marks, before} = Enum.split_while(out, &above(elem(&1, 0)))
    i = elem(List.first(before) || List.last(marks) || one, 1)
    sara_am(same_cluster(rest, old, i), [item(am - 1, i, bits) | marks] ++ [item(am + 26, i, bits) | before])
  end
  defp sara_am([item | rest], out), do: sara_am(rest, [item | out])
  defp sara_am([], out), do: Enum.reverse(out)

  # Digits with no letter go from left to right in all scripts.
  defp digits?(chars) do
    kinds = Enum.map(chars, &elem(Unicode.of(&1), 0))
    not Enum.any?(kinds, &(&1 in [:L, :R, :AL])) and Enum.any?(chars, &digit?/1)
  end
  defp digit?(c), do: elem(Unicode.of(c), 5) == :numeric and c != 0x66B

  # The parts of a Korean letter.
  defguardp lead(c) when c in 0x1100..0x115F or c in 0xA960..0xA97C
  defguardp vowel(c) when c in 0x1160..0x11A7 or c in 0xD7B0..0xD7C6
  defguardp tail(c) when c in 0x11A8..0x11FF or c in 0xD7CB..0xD7FB

  # An item is {character, or {:glyph, g, character} when a selector chose the glyph, cluster, bits, combining class, joining, bits of its features}.
  defp item(c, cluster, bits) do
    {_, _, _, joining, class, _, flags} = Unicode.of(c)
    # Some fonts have the features for the parts of a Korean letter in `calt` too, where they are wrong.
    bits = if lead(c) or vowel(c) or tail(c), do: bits &&& bnot(@bits["calt"]), else: bits
    {c, cluster, kind(c, flags), order(c, class), joining, bits}
  end
  defp kind(c, flags) do
    ignorable = (flags &&& 32) != 0 and c not in [0x115F, 0x1160, 0x3164, 0xFFA0] and c not in 0x1BCA0..0x1BCA3
    case c do
      0x200C -> @ignorable ||| @zwnj
      0x200D -> @ignorable ||| @zwj
      _ when c in 0x180B..0x180D or c in [0x180F, 0x34F] or c in 0xE0020..0xE007F -> @ignorable ||| @hidden
      _ -> if ignorable, do: @ignorable, else: 0
    end ||| if((flags &&& 3) != 0, do: @mark, else: 0) ||| if((flags &&& 1) != 0 and not ignorable, do: 3, else: 1)
  end
  # The order of marks that fonts expect. It differs from Unicode for Hebrew and Arabic. The numbers are after the source of HarfBuzz, `hb-unicode.hh`. Its license is in registry/HARFBUZZ-LICENSE.txt.
  @order Map.new(Enum.zip([10..35, [22, 15, 16, 17, 23, 18, 19, 20, 21, 14, 24, 12, 25, 13, 10, 11, 26, 28, 29, 30, 31, 32, 33, 27, 34, 35]]))
  defp order(_, class) when class in 10..35, do: @order[class]
  # Two marks of Telugu, a vowel of Thai and the vowels of Tibetan.
  defp order(_, 84), do: 4
  defp order(_, 91), do: 5
  defp order(_, 103), do: 3
  defp order(_, 130), do: 132
  defp order(_, 132), do: 131
  # SAKOT of Tai Tham and two marks of Tibetan.
  defp order(c, _) when c in [0x1A60, 0xFC6], do: 254
  defp order(0xF39, _), do: 127
  defp order(_, class), do: class

  # The clusters: a mark, a joiner with the picture after it, a tone of skin, the second half of a flag and a tag belong to the character before them.
  defp items(chars, f), do: items(chars, 0, 0, nil, f)
  defp items([], _, _, _, _), do: []
  defp items([c | rest], i, start, before, f) do
    {_, _, _, _, _, _, flags} = Unicode.of(c)
    flag = c in 0x1F1E6..0x1F1FF
    part = i > 0 and ((flags &&& 3) != 0 or c == 0x200D or (before == 0x200D and (flags &&& 8) != 0) or c in 0x1F3FB..0x1F3FF or (flag and before == :flag) or c in 0xFF9E..0xFF9F or c in 0xE0020..0xE007F)
    start = if part, do: start, else: i
    {c2, bits} = if f.direction == :rtl, do: mirrored(c, f.cmap), else: {c, @all}
    [item(c2, start, bits) | items(rest, i + 1, start, if(flag and not part, do: :flag, else: c), f)]
  end
  defp mirrored(c, cmap) do
    m = Unicode.mirror(c)
    if m != c and is_map_key(cmap, m), do: {m, @all}, else: {c, @all ||| @bits["rtlm"]}
  end

  # A run that goes against its script, such as Latin letters from right to left: the clusters turn around, and so do their numbers.
  defp turn(items, n) do
    items |> Enum.chunk_by(&elem(&1, 1)) |> Enum.reduce({[], n}, fn all, {out, last} ->
      {Enum.map(all, &put_elem(&1, 1, {elem(&1, 1), last})) ++ out, last}
    end) |> elem(0) |> turned()
  end
  # shortcut: numbers follow the places in the turned text, and `turn_back/3` gives those of the text again.
  defp turned(items) do
    {out, _} = items |> Enum.chunk_by(&elem(elem(&1, 1), 0)) |> Enum.map_reduce(0, fn all, at -> {Enum.map(all, &put_elem(&1, 1, at)), at + length(all)} end)
    Enum.concat(out)
  end
  defp turn_back(out, n, native) do
    # Each cluster ends where the next one starts, so its first character in the text is n minus that place.
    up = if native == :rtl, do: Enum.reverse(out), else: out
    up = up |> Enum.reverse() |> Enum.map_reduce({n, nil}, fn t, {last, now} ->
      c = elem(t, 1)
      last = if now != nil and c != elem(now, 0), do: elem(now, 0), else: last
      {put_elem(t, 1, n - last), {last, {c}}}
    end) |> elem(0)
    if native == :rtl, do: up, else: Enum.reverse(up)
  end

  # ---- Korean

  # The parts of a letter become one character when the font has it. If not, each part gets the feature for its place. `last` is how many items the letter at the start of `out` has.
  defp syllables([], out, _, _), do: Enum.reverse(out)
  defp syllables([{l, _, _, _, _, _} = one, {v, _, _, _, _, _} = two | rest], out, _, f) when lead(l) and vowel(v) do
    {parts, rest} = case rest do
      [{t, _, _, _, _, _} = three | rest] when tail(t) -> {[one, two, three], rest}
      _ -> {[one, two], rest}
    end
    syllable(one_letter(parts, f) || parts, same_cluster(rest, elem(List.last(parts), 1), elem(one, 1)), out, f)
  end
  defp syllables([{s, _, _, _, _, _} = one | rest], out, _, f) when s in 0xAC00..0xD7A3 do
    whole = is_map_key(f.cmap, s)
    {t, later} = case rest do
      [{t, _, _, _, _, _} = t1 | later] when tail(t) and rem(s - 0xAC00, 28) == 0 -> {t1, later}
      _ -> {nil, rest}
    end
    parts = if t || not whole, do: :unicode.characters_to_nfd_list([s])
    cond do
      new = t && one_letter([one, t], f) -> syllable(new, same_cluster(later, elem(t, 1), elem(one, 1)), out, f)
      parts && Enum.all?(parts, &is_map_key(f.cmap, &1)) ->
        parts = Enum.map(parts, &item(&1, elem(one, 1), elem(one, 5)))
        if whole, do: syllable(parts ++ [t], same_cluster(later, elem(t, 1), elem(one, 1)), out, f), else: syllable(parts, rest, out, f)
      true -> syllables(rest, [one | out], if(whole, do: 1, else: 0), f)
    end
  end
  # A mark for the tone goes before its letter, unless it has no width. With no letter it gets a circle.
  defp syllables([{c, _, _, _, _, _} = one | rest], out, last, f) when c in 0x302E..0x302F do
    flat = is_map_key(f.cmap, c) and elem(f.advances, f.cmap[c]) == 0
    cond do
      last > 0 and flat -> syllables(rest, [one | out], 0, f)
      last > 0 ->
        {letter, out} = Enum.split(out, last)
        syllables(rest, letter ++ [put_elem(one, 1, elem(List.last(letter), 1)) | out], 0, f)
      is_map_key(f.cmap, 0x25CC) ->
        # It keeps the kind and the order of the mark, as in HarfBuzz.
        circle = put_elem(one, 0, 0x25CC)
        syllables(rest, if(flat, do: [one, circle], else: [circle, one]) ++ out, 0, f)
      true -> syllables(rest, [one | out], 0, f)
    end
  end
  defp syllables([one | rest], out, _, f), do: syllables(rest, [one | out], 0, f)
  defp syllable([one], rest, out, f), do: syllables(rest, [one | out], 1, f)
  defp syllable([first | _] = parts, rest, out, f) do
    out = parts |> Enum.zip([@bits["ljmo"], @bits["vjmo"], @bits["tjmo"]]) |> Enum.reduce(out, fn {one, bit}, out -> [one |> put_elem(1, elem(first, 1)) |> add_bits(bit) | out] end)
    syllables(rest, out, length(parts), f)
  end
  defp one_letter([first | _] = parts, f) do
    with [c] <- :unicode.characters_to_nfc_list(Enum.map(parts, &elem(&1, 0))), true <- is_map_key(f.cmap, c), do: [item(c, elem(first, 1), elem(first, 5))], else: (_ -> nil)
  end

  # ---- A letter with its marks takes the form that the font has: composed first, then in parts

  defp normal([], _, out), do: Enum.reverse(out)
  defp normal([one | rest], f, out) do
    case marks(rest, []) do
      # In the scripts with syllables a letter in parts becomes one again, when any mark is in the text behind its first character.
      {[], rest} -> normal(rest, f, Enum.reverse(if(f.way, do: (if f.marks, do: together([one], rest != [], f), else: parts(one, split(elem(one, 0), false, f.cmap), f)), else: alone(one, f)), out))
      {marks, rest} -> normal(rest, f, Enum.reverse(together([one | marks], rest != [], f), out))
    end
  end
  defp marks([{_, _, k, _, _, _} = m | rest], acc) when (k &&& @mark) != 0, do: marks(rest, [m | acc])
  defp marks(rest, acc), do: {Enum.reverse(acc), rest}

  defp alone({c, _, _, _, _, _} = one, f), do: if(is_map_key(f.cmap, c), do: [one], else: parts(one, split(c, true, f.cmap), f))
  defp parts({_, cluster, _, _, _, bits}, [_ | _] = parts, _), do: Enum.map(parts, &item(&1, cluster, bits))
  defp parts({c, cluster, k, class, joining, bits} = one, nil, f) do
    cond do
      is_map_key(f.cmap, c) -> [one]
      is_map_key(@spaces, c) and f.space -> [{0x20, cluster, k ||| @spaces[c] <<< 32, class, joining, bits}]
      # A hyphen that does not end a line looks as one that does.
      c == 0x2011 and is_map_key(f.cmap, 0x2010) -> [item(0x2010, cluster, bits)]
      true -> [one]
    end
  end
  # The parts of a character, or nil. With `short` it stops as soon as the font has the first part.
  # The pages for the scripts of India want these whole. A font that has only their parts shows those.
  defp split(c, _, cmap) when c in [0x931, 0x9DC, 0x9DD, 0xB94] and is_map_key(cmap, c), do: nil
  # Five vowel signs of Khmer have a part that stands before the letter. Unicode does not say so.
  defp split(c, _, cmap) when c in [0x17BE, 0x17BF, 0x17C0, 0x17C4, 0x17C5], do: if(is_map_key(cmap, 0x17C1) and is_map_key(cmap, c), do: [0x17C1, c])
  defp split(c, short, cmap) do
    with [_, _ | _] = all <- :unicode.characters_to_nfd_list([c]), {front, [last]} <- Enum.split(all, -1), true <- is_map_key(cmap, last) do
      case :unicode.characters_to_nfc_list(front) do
        [a] when short and is_map_key(cmap, a) -> [a, last]
        [a] -> if more = split(a, short, cmap), do: more ++ [last], else: (if is_map_key(cmap, a), do: [a, last])
        _ -> if Enum.all?(front, &is_map_key(cmap, &1)), do: all
      end
    else
      [a] when a != c -> if is_map_key(cmap, a), do: [a], else: split(a, short, cmap)
      _ -> nil
    end
  end

  defp together(items, more, f) do
    if Enum.any?(items, &selector?/1) do
      selectors(items, f)
    else
      # HarfBuzz composes nothing in a Korean text.
      if f.script == :Hang do
        items |> Enum.flat_map(&alone(&1, f)) |> sort(f) |> joiners(more)
      else
        [first | rest] = items |> Enum.flat_map(&parts(&1, split(elem(&1, 0), false, f.cmap), f)) |> sort(f) |> joiners(more)
        compose(first, [], nil, rest, f)
      end
    end
  end
  defp selector?({c, _, _, _, _, _}), do: c in 0xFE00..0xFE0F or c in 0xE0100..0xE01EF
  # shortcut: marks behind a selector that the font does not know keep their order, and HarfBuzz sorts them. Seen only in random text (4 of 4,500).
  defp selectors([{c, _, _, _, _, _} = one, s | rest] = all, f) do
    cond do
      not selector?(s) -> [one | selectors(tl(all), f)]
      g = f.variants[{c, elem(s, 0)}] -> [put_elem(one, 0, {:glyph, g, c}) | skip_selectors(rest, f)]
      true -> [one, s | skip_selectors(rest, f)]
    end
  end
  defp selectors(rest, _), do: rest
  defp skip_selectors([s | rest] = all, f), do: if(selector?(s), do: [s | skip_selectors(rest, f)], else: selectors(all, f))
  defp skip_selectors([], _), do: []

  # Marks in their order. HarfBuzz sorts at most 32 in a row, and so does this.
  defp sort(items, f) do
    items |> Enum.chunk_by(&(elem(&1, 3) == 0)) |> Enum.flat_map(fn all ->
      if elem(hd(all), 3) == 0 or length(all) > 32, do: all, else: all |> Enum.sort_by(&elem(&1, 3)) |> reorder(if(f.arabic, do: :Arab, else: f.script))
    end)
  end
  # Small letters of Arabic, which Syriac can have too, that change a letter stand before its other marks.
  @small [0x654, 0x655, 0x658, 0x6DC, 0x6E3, 0x6E7, 0x6E8, 0x8CA, 0x8CB, 0x8CD, 0x8CE, 0x8CF, 0x8D3, 0x8F3]
  defp reorder(marks, :Arab) do
    Enum.reduce([{220, 22}, {230, 26}], {[], marks}, fn {class, new}, {front, marks} ->
      {low, rest} = Enum.split_while(marks, &(elem(&1, 3) < class))
      {small, rest} = Enum.split_while(rest, &(elem(&1, 3) == class and elem(&1, 0) in @small))
      {front ++ Enum.map(small, &put_elem(&1, 3, new)), low ++ rest}
    end) |> then(fn {front, rest} -> front ++ rest end)
  end
  # A meteg goes before a sheva or hiriq that follows a patah or qamats.
  defp reorder([a, b, c | rest], :Hebr) do
    if elem(a, 3) in [20, 21] and elem(b, 3) in [22, 23] and elem(c, 3) in [25, 220], do: [a, c, b | rest], else: [a | reorder([b, c | rest], :Hebr)]
  end
  defp reorder(marks, _), do: marks
  # A joiner of marks (U+034F) that did not keep two marks from their order is skipped as other characters with no picture.
  defp joiners([a, {0x34F, _, k, _, _, _} = j | rest], more) do
    keep = case rest do [b | _] -> elem(b, 3) == 0 or elem(a, 3) <= elem(b, 3); [] -> more end
    [a | joiners([if(keep, do: put_elem(j, 2, k &&& bnot(@hidden)), else: j) | rest], more)]
  end
  defp joiners([a | rest], more), do: [a | joiners(rest, more)]
  defp joiners([], _), do: []

  # `between` has the marks after the starter that stay, the last one first, and `last` the class of that one.
  defp compose(s, between, _, [], _), do: [s | Enum.reverse(between)]
  defp compose(s, between, last, [{_, _, k, class, _, _} = m | rest], f) do
    # A vowel sign that has two parts stays in parts, in the scripts with syllables.
    c = (k &&& @mark) != 0 and (f.way == nil or (elem(s, 2) &&& @mark) == 0) and (last == nil or last < class) and pair(elem(s, 0), elem(m, 0), f)
    cond do
      c && is_map_key(f.cmap, c) -> compose(item(c, elem(s, 1), elem(s, 5)), same_cluster(between, elem(m, 1), elem(s, 1)), last, same_cluster(rest, elem(m, 1), elem(s, 1)), f)
      class == 0 -> [s | Enum.reverse(between, compose(m, [], nil, rest, f))]
      true -> compose(s, [m | between], class, rest, f)
    end
  end
  # The items at the start that have the cluster `old`, with `new`.
  defp same_cluster([one | rest], old, new) when elem(one, 1) == old and old != new, do: [put_elem(one, 1, new) | same_cluster(rest, old, new)]
  defp same_cluster(rest, _, _), do: rest
  # Letters of Hebrew with a mark in one character, for old fonts with no rules for marks. Unicode does not compose these.
  @hebrew for(c <- 0xFB1D..0xFB4E, [a, b] <- [:unicode.characters_to_nfd_list([c])], into: %{}, do: {{a, b}, c}) |> Map.merge(%{{0xFB49, 0x5C1} => 0xFB2C, {0xFB2A, 0x5BC} => 0xFB2C, {0xFB49, 0x5C2} => 0xFB2D, {0xFB2B, 0x5BC} => 0xFB2D})
  defp pair(0x9AF, 0x9BC, %{way: Indic}), do: 0x9DF
  defp pair(a, b, f) do
    case :unicode.characters_to_nfc_list([a, b]) do
      [c] -> c
      _ -> if f.script == :Hebr and not f.mark, do: @hebrew[{a, b}]
    end
  end

  # ---- The bits of the features that are for some letters only

  # 1/2 with the slash U+2044: the digits before it and after it have features of their own.
  defp fraction(items, f, native) do
    if f.fraction and Enum.any?(items, &(elem(&1, 0) == 0x2044)) do
      {before, later} = {@bits["frac"] ||| @bits["numr"], @bits["frac"] ||| @bits["dnom"]}
      {before, later} = if native == :rtl, do: {later, before}, else: {before, later}
      fraction(items, [], 0, [], before, later)
    else
      items
    end
  end
  defp fraction([], digits, _, out, _, _), do: Enum.reverse(digits ++ out)
  defp fraction([one | rest], digits, bits, out, before, later) do
    c = elem(one, 0)
    cond do
      is_integer(c) and digit?(c) -> fraction(rest, [add_bits(one, bits) | digits], bits, out, before, later)
      c == 0x2044 and digits != [] and match?([{n, _, _, _, _, _} | _] when is_integer(n), rest) and digit?(elem(hd(rest), 0)) ->
        fraction(rest, [], later, [add_bits(one, @bits["frac"]) | Enum.map(digits, &add_bits(&1, before))] ++ out, before, later)
      true -> fraction(rest, [], 0, [one | digits ++ out], before, later)
    end
  end
  defp add_bits(one, bits), do: put_elem(one, 5, elem(one, 5) ||| bits)

  # An Arabic letter gets the bit of its form. `before` says that the letter before it joins on. The marks between two letters do not count.
  defp join(items) do
    {items, _} = Enum.map_reduce(items, false, fn one, before ->
      case elem(one, 4) do
        :T -> {{one, false}, before}
        t -> {{one, before and t in [:D, :R, :C]}, t in [:D, :L, :C]}
      end
    end)
    items |> Enum.reverse() |> Enum.map_reduce(false, fn {one, before}, later ->
      case elem(one, 4) do
        :T -> {one, later}
        t ->
          later_joins = later and t in [:D, :L, :C]
          bits = cond do
            t == :U -> 0
            before and later_joins -> @bits["medi"]
            before -> @bits["fina"]
            later_joins -> @bits["init"]
            true -> @bits["isol"]
          end
          {add_bits(one, bits), t in [:D, :R, :C]}
      end
    end) |> elem(0) |> Enum.reverse()
  end

  # The letter Alaph of Syriac has three more forms. `before` is the last letter before it. Behind one that does not join on, Alaph has a form of its own, and another one behind Dalath and Rish.
  # When a letter follows that joins to the right, these two become `isol` again, and a joined Alaph takes `med2`.
  # It gives what the table of states in `hb-ot-shaper-arabic.cc` of HarfBuzz gives. Its license is in registry/HARFBUZZ-LICENSE.txt.
  defp alaph([], _), do: []
  defp alaph([one | rest], before) when elem(one, 4) == :T, do: [one | alaph(rest, before)]
  defp alaph([{0x710, _, _, _, _, bits} = one | rest], before) do
    later = Enum.find(rest, &(elem(&1, 4) != :T))
    inside = later != nil and elem(later, 4) in [:R, :D, :C]
    form = cond do
      (bits &&& @bits["fina"]) != 0 -> if inside, do: "med2", else: "fina"
      inside or before == nil or elem(before, 4) != :R -> "isol"
      character(elem(before, 0)) in [0x715, 0x716, 0x72A, 0x72F] -> "fin3"
      true -> "fin2"
    end
    [put_elem(one, 5, (bits &&& bnot(@bits["isol"] ||| @bits["fina"])) ||| @bits[form]) | alaph(rest, one)]
  end
  defp alaph([one | rest], _), do: [one | alaph(rest, one)]

  # The line of the mark U+070F ends where the word ends: at a space, a sign or a Latin letter.
  defp word_ends(items, plan) do
    if plan.stretch and Enum.any?(items, &(elem(&1, 0) == 0x70F)) do
      Enum.map(items, fn one ->
        c = character(elem(one, 0))
        if c in 0xD800..0xDFFF or <<c::utf8>> =~ ~r/[\p{P}\p{Z}\p{Cc}\p{Cf}\p{Lu}\p{Ll}\p{Lt}]/u, do: add_bits(one, @ends), else: one
      end)
    else
      items
    end
  end

  defp character({:glyph, _, c}), do: c
  defp character(c), do: c
  defp glyph({c, cluster, k, _, _, bits}, f) do
    g = case c do {:glyph, g, _} -> g; _ -> Map.get(f.cmap, c, 0) end
    {g, cluster, if(f.classes, do: (k &&& bnot(0xFFFFFF)) ||| Map.get(f.class, g, 0), else: k), 0, 0, bits}
  end

  # ---- The lookups. A glyph is {glyph, cluster, class and bits, ligature, part, bits of its features}, and for the places also
  # {width, x, y, what it hangs on, its place in the run, the letters before it}.
  # A part of a ligature is 1 or more for a mark, and -n for the ligature itself, which has n parts. 0 is all others.

  defp run(glyphs, f) do
    # What a rule does not skip although it has no picture: the letters of a ligature, and those around a rule.
    f = Map.merge(f, %{all: f.subs, own: @zwnj ||| @hidden, zwj: if(f.arabic or f.way != nil, do: @zwj, else: 0), around: @hidden})
    {glyphs, tired} = lookups(f.sub, glyphs, f)
    glyphs = if f.way, do: Enum.map(glyphs, &Tuple.delete_at(&1, 6)), else: glyphs
    glyphs = place(glyphs, f)
    if tired, do: glyphs, else: f.pos |> lookups(glyphs, %{f | all: f.poss, own: 0, zwj: @zwj, around: 0}) |> elem(0)
  end
  defp lookups([], glyphs, _), do: {glyphs, false}
  defp lookups([one | rest], glyphs, f) do
    case (try do lookup(one, glyphs, f) catch :tired -> :tired end) do
      :tired ->
        # One line for each font, in each process.
        Process.put({__MODULE__, f.name}, true) || :logger.warning("a text needs too much work with #{f.name}, so it shows without some of its lookups")
        {glyphs, true}
      glyphs -> lookups(rest, glyphs, f)
    end
  end
  defp lookup(:syllables, glyphs, f), do: f.way.syllables(glyphs)
  # What the feature `stch` cut are the pieces of a line, and each second one can repeat.
  defp lookup(:pieces, glyphs, _), do: Enum.map(glyphs, &if((elem(&1, 2) &&& @multiplied) != 0, do: put_elem(&1, 5, elem(&1, 5) ||| if(rem(part(&1), 2) == 1, do: @piece ||| @repeats, else: @piece)), else: &1))
  defp lookup(step, glyphs, f) when is_atom(step), do: apply(f.way, step, [glyphs, Map.put(f.order, :would, &would?(f, &1, &2))])
  # Most lookups have none of the glyphs, so look first.
  defp lookup({{by, flag, set, back, tables}, bits, n}, glyphs, f) do
    spend(f, length(glyphs))
    l = {by, flag, set, tables, bits, n, @deep}
    f = if (bits &&& @sees_zwj) != 0, do: %{f | own: f.own ||| f.zwj}, else: f
    f = if (bits &&& @sees_zwnj) != 0, do: %{f | around: f.around ||| @zwnj}, else: f
    cond do
      not any?(glyphs, by) -> glyphs
      back -> walk_back(Enum.reverse(glyphs), [], l, f)
      true -> walk(glyphs, [], l, f)
    end
  end
  defp any?([], _), do: false
  defp any?([g | rest], by), do: is_map_key(by, elem(g, 0)) or any?(rest, by)
  defp spend(f, n), do: if(:atomics.sub_get(f.counts, 1, n) < 0, do: throw(:tired))

  defp walk([], done, _, _), do: Enum.reverse(done)
  defp walk([g | rest] = here, done, {by, flag, set, _, bits, _, _} = l, f) do
    id = elem(g, 0)
    case by do
      %{^id => parts} when (:erlang.element(6, g) &&& bits) != 0 ->
        case not skip?(g, flag, set) && use_first(parts, here, done, l, f) do
          {here, done, _, _} -> walk(here, done, l, f)
          _ -> walk(rest, [g | done], l, f)
        end
      _ -> walk(rest, [g | done], l, f)
    end
  end
  defp walk_back([], after_it, _, _), do: after_it
  defp walk_back([g | rest], after_it, {by, flag, set, tables, bits, _, _} = l, f) do
    parts = if (elem(g, 5) &&& bits) != 0 and not skip?(g, flag, set), do: Map.get(by, elem(g, 0), []), else: []
    new = Enum.find_value(parts, fn {i, new} ->
      spend(f, 1)
      # A wrong font can have parts of another kind here.
      with {:reverse, back, ahead} <- elem(tables, i), near = near(g, bits), true <- find(back, nil, rest, near, l, f), true <- find(ahead, nil, after_it, near, l, f), do: new, else: (_ -> nil)
    end)
    walk_back(rest, [if(new, do: change(f, g, new), else: g) | after_it], l, f)
  end

  # The flags say which glyphs a lookup does not see at all.
  defp skip?(_, 0, _), do: false
  defp skip?(g, flag, set) do
    k = elem(g, 2)
    case k &&& 255 do
      1 -> (flag &&& 2) != 0
      2 -> (flag &&& 4) != 0
      3 -> (flag &&& 8) != 0 or if(set, do: not is_map_key(set, elem(g, 0)), else: flag >>> 8 != 0 and flag >>> 8 != (k >>> 8 &&& 0xFFFF))
      _ -> false
    end
  end
  # And a glyph with no picture is seen only by a rule that names it.
  defp perhaps?(g, seen), do: (elem(g, 2) &&& @ignorable) != 0 and (elem(g, 2) &&& seen) == 0

  defp use_first([], _, _, _, _), do: nil
  defp use_first([{i, e} | rest], here, done, {_, _, _, tables, _, _, _} = l, f) do
    spend(f, 1)
    use(elem(tables, i), e, here, done, l, f) || use_first(rest, here, done, l, f)
  end

  defp change(f, g, new, none \\ nil) do
    k = elem(g, 2)
    class = if f.classes, do: Map.get(f.class, new, 0), else: none || (k &&& 0xFFFFFF)
    g |> put_elem(0, new) |> put_elem(2, (k &&& @kept) ||| class ||| @changed)
  end
  defp mark?(g), do: (elem(g, 2) &&& 255) == 3
  defp part(g), do: max(elem(g, 4), 0)
  defp size_of(g), do: if(elem(g, 4) < 0 and (elem(g, 2) &&& 255) == 2, do: -elem(g, 4), else: 1)
  # The later pieces of a letter that a lookup cut are no parts of their own.
  defp size_in(g), do: if((elem(g, 2) &&& @multiplied) != 0 and part(g) > 0, do: 0, else: size_of(g))

  # Each part of a lookup gives {glyphs from here, glyphs done, how many it put on `done`, how many the text has more}, or nil when it does not fit.
  defp use({:one}, new, [g | rest], done, _, f), do: {rest, [change(f, g, new) | done], 1, 0}
  defp use({:choice}, news, [g | rest], done, l, f), do: if(elem(l, 5) in 1..tuple_size(news)//1, do: {rest, [change(f, g, elem(news, elem(l, 5) - 1)) | done], 1, 0})
  defp use({:many}, [new], [g | rest], done, _, f), do: {rest, [change(f, g, new) | done], 1, 0}
  defp use({:many}, [], [g | rest], [], _, f), do: {if(rest == [], do: [], else: relabel(rest, elem(hd(rest), 1), elem(g, 1), f)), [], 0, -1}
  defp use({:many}, [], [_ | rest], done, _, _), do: {rest, done, 0, -1}
  defp use({:many}, news, [g | rest], done, _, f) do
    n = length(news)
    spend(f, n)
    if :atomics.sub_get(f.counts, 2, n - 1) < 0, do: throw(:tired)
    none = if (elem(g, 2) &&& 255) == 2, do: 1
    {done, _} = Enum.reduce(news, {done, 0}, fn new, {done, i} ->
      new = change(f, g, new, none)
      new = put_elem(new, 2, elem(new, 2) ||| @multiplied)
      {[if(elem(g, 3) == 0, do: put_elem(new, 4, i), else: new) | done], i + 1}
    end)
    {rest, done, n, n - 1}
  end
  defp use({:ligature}, [], _, _, _, _), do: nil
  defp use({:ligature} = t, [{parts, new} | more], [g | rest] = here, done, l, f) do
    spend(f, 1)
    case parts do
      [] -> {rest, [change(f, g, new) | done], 1, 0}
      _ -> case input(parts, nil, here, done, l, f) do
        {places, _, _} -> ligate(new, here, done, places, f)
        nil -> use(t, more, here, done, l, f)
      end
    end
  end
  defp use({:context, _, _, _, rules} = t, k, here, done, l, f) when is_integer(k), do: use(t, Map.get(rules, k, []), here, done, l, f)
  defp use({:context, _, _, _, _}, [], _, _, _, _), do: nil
  defp use({:context, b, i, a, _} = t, [{back, input, ahead, calls} | more], here, done, l, f) do
    spend(f, 1)
    near = near(hd(here), elem(l, 4))
    with {places, last, rest} <- input(input, i, here, done, l, f), true <- find(back, b, done, near, l, f), true <- find(ahead, a, rest, near, l, f) do
      call(calls, [0 | places], last + 1, here, done, 0, 0, l, f)
    else
      _ -> use(t, more, here, done, l, f)
    end
  end
  defp use({:reverse, _, _}, _, _, _, _, _), do: nil
  defp use({:add}, v, [g | rest], done, _, f), do: {rest, [add(g, v, f) | done], 1, 0}
  defp use({:pair, pairs, two}, o, [g | rest], done, l, f) do
    with {between, [n | rest]} <- next(rest, l, f, []), %{} = all <- pairs[o], {a, b} <- Map.get(all, elem(n, 0)), do: pair(g, between, n, rest, a, b, two, done, f)
  end
  defp use({:grid, classes, n2, w, f1, f2, grid}, o, [g | rest], done, l, f) do
    with {between, [n | rest]} <- next(rest, l, f, []), c = Map.get(classes, elem(n, 0), 0), true <- c < n2 do
      o = o + c * w
      pair(g, between, n, rest, value(grid, o, f1), if(f2 != 0, do: value(grid, o + w - size(f2), f2)), f2 != 0, done, f)
    else
      _ -> nil
    end
  end
  defp use({:cursive, exits} = t, {ex, ey} = e, [g | rest] = here, done, {_, flag, _, _, _, _, _} = l, f) do
    with {between, [p | before]} <- next(done, l, f, []), {ox, oy} <- Map.get(exits, elem(p, 0)),
         {_, _, false} <- (if (flag &&& 1) != 0, do: {p, g, chained?(p, g)}, else: {g, p, chained?(g, p)}) do
      {p, g} = if f.native == :rtl do
        d = round(ox) + elem(p, 7)
        {p |> put_elem(6, elem(p, 6) - d) |> put_elem(7, elem(p, 7) - d), put_elem(g, 6, round(ex) + elem(g, 7))}
      else
        d = round(ex) + elem(g, 7)
        {put_elem(p, 6, round(ox) + elem(p, 7)), g |> put_elem(6, elem(g, 6) - d) |> put_elem(7, elem(g, 7) - d)}
      end
      high(f)
      # With the flag "right to left" the first letter hangs on the second one.
      {p, g} = if (flag &&& 1) != 0, do: {hold(p, g, round(ey - oy)), free(g, p)}, else: {free(p, g), hold(g, p, round(oy - ey))}
      {rest, [g | Enum.reverse(between, [p | before])], 1, 0}
    else
      {child, parent, true} ->
        {here, done} = loosen(elem(child, 10), elem(parent, 10), here, done, f)
        use(t, e, here, done, l, f)
      _ -> nil
    end
  end
  defp use({:base, bases}, {class, a}, [g | rest], done, _, f) do
    with {i, _, row} <- letter(elem(g, 11), bases, :base, f), {_, _} = b <- elem(row, class), do: {rest, [hang(g, a, b, i, high(g, i, done, rest, f), f) | done], 1, 0}
  end
  defp use({:ligature_mark, bases}, {class, a}, [g | rest], done, _, f) do
    with {i, id, rows} when rows != {} <- letter(elem(g, 11), bases, :ligature, f) do
      n = tuple_size(rows)
      k = if elem(g, 3) != 0 and elem(g, 3) == id and part(g) > 0, do: min(part(g), n), else: n
      with {_, _} = b <- elem(elem(rows, k - 1), class), do: {rest, [hang(g, a, b, i, high(g, i, done, rest, f), f) | done], 1, 0}
    else
      _ -> nil
    end
  end
  defp use({:mark, bases}, {class, a}, [g | rest], done, {by, flag, set, tables, bits, n, deep}, f) do
    with {_, [b | _]} <- next(done, {by, flag &&& 0xFFF1, set, tables, bits, n, deep}, f, []), true <- mark?(b) and same?(g, b), row when row != nil <- bases[elem(b, 0)], {_, _} = to <- elem(row, class) do
      {rest, [hang(g, a, to, elem(b, 10), height(elem(b, 10), elem(g, 10), done, rest, f), f) | done], 1, 0}
    else
      _ -> nil
    end
  end

  # Two marks on one letter, on one part of a ligature, or one of the two is a ligature.
  defp same?(a, b) do
    {i, j} = {elem(a, 3), elem(b, 3)}
    if i == j, do: i == 0 or part(a) == part(b), else: (i > 0 and part(a) == 0) or (j > 0 and part(b) == 0)
  end
  # `place/2` gave each mark the letters before it as a chain, so a mark does not walk over the others.
  defp letter(nil, _, _, _), do: nil
  # A lookup that does not see U+200D looks behind it.
  defp letter({_, _, _, :joiner, _, before}, bases, kind, %{own: 0} = f), do: (spend(f, 1); letter(before, bases, kind, f))
  defp letter({i, g, id, first, whole, before}, bases, kind, f) do
    case bases do
      %{^g => row} -> {i, id, row}
      _ -> if if(kind == :base, do: first, else: whole), do: nil, else: (spend(f, 1); letter(before, bases, kind, f))
    end
  end
  # The height of the letter counts as it is now. A later lookup that moves the letter up does not move the mark.
  defp hang(g, {mx, my}, {bx, by}, i, height, f) do
    # A wrong font can hang a letter as a mark.
    mark?(g) || high(f)
    g |> put_elem(7, round(bx - mx)) |> put_elem(8, round(by - my) + height) |> put_elem(9, {:mark, i})
  end
  # Most fonts leave all letters on the line, so a letter with many marks needs no walk back from each one.
  defp high(f), do: :atomics.put(f.counts, 4, 1)
  defp high(g, i, done, rest, f), do: if(:atomics.get(f.counts, 4) == 1, do: height(i, elem(g, 10), done, rest, f), else: 0)
  # In a wrong font the line of the letter can come back to the mark itself, which has no height yet. A circle beside the mark ends with the steps.
  defp height(at, at, _, _, _), do: 0
  defp height(i, at, done, rest, f) do
    spend(f, abs(at - i))
    b = if i < at, do: Enum.at(done, at - i - 1), else: Enum.at(rest, i - at - 1)
    case elem(b, 9) do
      {:line, j} -> elem(b, 8) + height(j, at, done, rest, f)
      _ -> elem(b, 8)
    end
  end
  defp hold(g, on, y), do: g |> put_elem(8, y) |> put_elem(9, {:line, elem(on, 10)})
  defp free(g, from), do: if(elem(g, 9) == {:line, elem(from, 10)}, do: g |> put_elem(8, 0) |> put_elem(9, nil), else: g)
  # A letter that hangs on another one, and now gets a new one to hang on: the chain that it was in turns around, so all of it hangs on this letter.
  defp chained?(child, parent), do: match?({:line, i} when i != :erlang.element(11, parent), elem(child, 9))
  defp loosen(i, parent, here, done, f) do
    all = Map.new(done ++ here, &{elem(&1, 10), &1})
    # shortcut: this reads the whole text, which takes as long as 16 steps for each glyph. It is needed only for a line that turns around, which no text of the comparison has.
    spend(f, 16 * map_size(all))
    all = loosen(all, i, parent)
    {Enum.map(here, &all[elem(&1, 10)]), Enum.map(done, &all[elem(&1, 10)])}
  end
  defp loosen(all, i, parent) do
    g = all[i]
    case elem(g, 9) do
      {:line, j} ->
        all = Map.put(all, i, put_elem(g, 9, nil))
        if j == parent, do: all, else: all |> loosen(j, parent) |> Map.update!(j, &(&1 |> put_elem(8, -elem(g, 8)) |> put_elem(9, {:line, i})))
      _ -> all
    end
  end
  defp pair(g, between, n, rest, a, b, two, done, f) do
    k = length(between)
    done = between ++ [add(g, a, f) | done]
    if two, do: {rest, [add(n, b, f) | done], k + 2, 0}, else: {[add(n, b, f) | rest], done, k + 1, 0}
  end
  defp add(g, nil, _), do: g
  defp add({g, c, k, l, p, m, w, x, y, on, i, before}, {dx, dy, dw}, f) do
    if dy != 0, do: high(f)
    {g, c, k, l, p, m, w + dw, x + dx, y + dy, on, i, before}
  end

  # The next glyph that the lookup sees, and those between, the last one first.
  defp next([], _, _, _), do: nil
  defp next([g | rest] = all, {_, flag, set, _, _, _, _} = l, f, between) do
    if skip?(g, flag, set) or perhaps?(g, f.own), do: (spend(f, 1); next(rest, l, f, [g | between])), else: {between, all}
  end

  # The glyphs around a rule. `near` is the number of the syllable that they must be in, or nil.
  defp find([], _, _, _, _, _), do: true
  defp find(_, _, [], _, _, _), do: false
  defp find([t | more] = all, map, [g | rest], near, {_, flag, set, _, _, _, _} = l, f) do
    cond do
      skip?(g, flag, set) -> spend(f, 1); find(all, map, rest, near, l, f)
      hit?(t, map, elem(g, 0)) and (near == nil or elem(elem(g, 6), 0) == near) -> spend(f, 1); find(more, map, rest, near, l, f)
      perhaps?(g, f.around) -> spend(f, 1); find(all, map, rest, near, l, f)
      true -> false
    end
  end
  defp near(g, bits), do: if((bits &&& @in_syllable) != 0, do: elem(elem(g, 6), 0))
  defp hit?(t, _, g) when is_map(t), do: is_map_key(t, g)
  defp hit?(t, nil, g), do: t == g
  defp hit?(t, map, g), do: Map.get(map, g, 0) == t

  # The glyphs of a rule after the first one: {their places from here, the last place, the glyphs after it}.
  defp input(tests, map, [g | rest], done, l, f), do: input(tests, map, rest, 1, 0, [], g, done, l, f)
  defp input([], _, rest, _, last, places, _, _, _, _), do: {Enum.reverse(places), last, rest}
  defp input(_, _, [], _, _, _, _, _, _, _), do: nil
  defp input([t | more] = all, map, [g | rest], i, last, places, first, done, {_, flag, set, _, bits, _, _} = l, f) do
    cond do
      skip?(g, flag, set) -> spend(f, 1); input(all, map, rest, i + 1, last, places, first, done, l, f)
      (elem(g, 5) &&& bits) != 0 and hit?(t, map, elem(g, 0)) and ((bits &&& @in_syllable) == 0 or elem(elem(g, 6), 0) == elem(elem(first, 6), 0)) ->
        spend(f, 1)
        if together?(first, g, done, l, f), do: input(more, map, rest, i + 1, i, [i | places], first, done, l, f)
      perhaps?(g, f.own) -> spend(f, 1); input(all, map, rest, i + 1, last, places, first, done, l, f)
      true -> nil
    end
  end
  # Marks on two parts of a ligature do not belong together, unless the lookup does not see the ligature.
  defp together?(a, b, done, l, f) do
    {i, j} = {elem(a, 3), elem(b, 3)}
    if i != 0 and part(a) > 0, do: (i == j and part(a) == part(b)) or unseen?(done, i, l, f), else: j == 0 or part(b) == 0 or i == j
  end
  defp unseen?([g | rest], id, {_, flag, set, _, _, _, _} = l, f) when elem(g, 3) == id do
    spend(f, 1)
    if part(g) == 0, do: skip?(g, flag, set), else: unseen?(rest, id, l, f)
  end
  defp unseen?(_, _, _, _), do: false

  # Takes the glyphs at the places out. The marks between them get the part of the new ligature that they stand on.
  defp ligate(new, [g | rest], done, places, f) do
    matched = matched(rest, 1, places)
    marks = Enum.all?(matched, &mark?/1)
    # A letter with a mark stays a letter, and marks that become one keep their place on an older ligature.
    own = marks and (elem(g, 2) &&& 255) in [1, 3]
    id = if own, do: 0, else: :atomics.add_get(f.counts, 3, 1)
    lig = if own, do: change(f, g, new), else: f |> change(g, new, 2) |> put_elem(3, id) |> put_elem(4, -min(Enum.reduce(matched, size_of(g), &(size_in(&1) + &2)), @most_parts))
    lig = put_elem(lig, 2, (elem(lig, 2) &&& 0x8FFFFFFF) ||| @ligated)
    cluster = elem(g, 1)
    {between, rest, last, so_far} = ligate(rest, 1, places, [], g, size_of(g), {id, own, cluster})
    n = if(last == g, do: size_of(g), else: size_in(last))
    rest = if (own and mark?(g)) or elem(last, 3) == 0, do: rest, else: again(rest, elem(last, 3), id, so_far - n, n, f)
    {relabel(rest, elem(last, 1), cluster, f), between ++ [lig | done], length(between) + 1, -length(places)}
  end
  defp ligate(rest, _, [], between, last, so_far, _), do: {between, rest, last, so_far}
  defp ligate([g | rest], i, [i | places], between, _, so_far, how), do: ligate(rest, i + 1, places, between, g, so_far + size_in(g), how)
  defp ligate([g | rest], i, places, between, last, so_far, {id, own, cluster} = how) do
    n = if so_far == size_of(last) and between == [], do: size_of(last), else: size_in(last)
    k = if part(g) == 0, do: n, else: min(part(g), n)
    m = if own, do: g, else: g |> put_elem(3, id) |> put_elem(4, so_far - n + k)
    ligate(rest, i + 1, places, [put_elem(m, 1, cluster) | between], last, so_far, how)
  end
  defp matched(_, _, []), do: []
  defp matched([g | rest], i, [i | places]), do: [g | matched(rest, i + 1, places)]
  defp matched([_ | rest], i, places), do: matched(rest, i + 1, places)
  # Marks after the ligature that stood on its last part.
  defp again([g | rest], old, id, before, n, f) when elem(g, 3) == old and elem(g, 4) > 0 do
    spend(f, 1)
    [g |> put_elem(3, id) |> put_elem(4, before + min(elem(g, 4), n)) | again(rest, old, id, before, n, f)]
  end
  defp again(rest, _, _, _, _, _), do: rest
  # All glyphs of a cluster get the new number of it.
  defp relabel(rest, same, same, _), do: rest
  defp relabel([g | rest], old, new, f) when elem(g, 1) == old, do: (spend(f, 1); [put_elem(g, 1, new) | relabel(rest, old, new, f)])
  defp relabel(rest, _, _, _), do: rest

  # The lookups that a rule calls, each one at a place of the rule. `at` is where `here` starts, `stop` the end of the rule, and `more` how many glyphs the text has more.
  defp call([], _, stop, here, done, at, more, _, f) do
    {here, done} = move(here, done, stop - at, f)
    {here, done, stop, more}
  end
  defp call([{i, l} | calls], places, stop, here, done, at, more, outer, f) do
    spend(f, 1)
    deep = elem(outer, 6)
    with p when p != nil <- Enum.at(places, i), {here, done} when here != [] <- move(here, done, p - at, f) do
      parts = case f.all do
        %{^l => {by, flag, set, _, tables}} when deep > 0 -> {Map.get(by, elem(hd(here), 0), []), {by, flag, set, tables, elem(outer, 4), elem(outer, 5), deep - 1}}
        _ -> {[], nil}
      end
      case use_first(elem(parts, 0), here, done, elem(parts, 1), f) do
        nil -> call(calls, places, stop, here, done, p, more, outer, f)
        {here, done, k, d} ->
          {places, stop} = shift(places, i, p, d, stop + d)
          call(calls, places, stop, here, done, p + k, more + d, outer, f)
      end
    else
      nil -> call(calls, places, stop, here, done, at, more, outer, f)
      {here, done} -> call(calls, places, stop, here, done, at + min(Enum.at(places, i) - at, 0), more, outer, f)
    end
  end
  # The places after a lookup that made the text longer or shorter. HarfBuzz takes new glyphs as places of the rule, and those that went as the next places.
  defp shift(places, _, _, 0, stop), do: {places, stop}
  defp shift(places, i, p, d, stop) do
    {d, stop} = if stop < p, do: {d + p - stop, p}, else: {d, stop}
    {front, rest} = Enum.split(places, i + 1)
    cond do
      d > 0 and d + length(places) > @long -> {places, stop}
      d > 0 -> {front ++ Enum.to_list((p + 1)..(p + d)) ++ Enum.map(rest, &(&1 + d)), stop}
      true -> (d = max(d, -length(rest)); {front ++ (rest |> Enum.drop(-d) |> Enum.map(&(&1 + d))), stop})
    end
  end
  defp move(here, done, 0, _), do: {here, done}
  defp move(here, done, n, f), do: (spend(f, abs(n)); move(here, done, n))
  defp move(here, done, 0), do: {here, done}
  defp move([g | here], done, n) when n > 0, do: move(here, [g | done], n - 1)
  defp move(here, [g | done], n) when n < 0, do: move([g | here], done, n + 1)
  defp move(here, done, _), do: {here, done}

  # ---- The places

  # Widths, and for each mark the letters before it: {place, glyph, ligature, true when a mark can hang on it in any case, the same for a lookup of ligatures, those before}.
  defp place(glyphs, f) do
    # Some fonts for the scripts with syllables join marks to a glyph that they do not call a mark.
    marks = f.way != nil or Enum.any?(glyphs, &mark?/1)
    place(glyphs, 0, nil, nil, marks, f)
  end
  defp place([], _, _, _, _, _), do: []
  defp place([{g, c, k, l, p, m} = one | rest], i, last, before, marks, f) do
    w = if g < f.wide, do: elem(f.advances, g), else: 0
    w = if k >>> 32 == 0, do: w, else: space(k >>> 32, w, f)
    # Of joiners that follow each other the last one is enough, so a mark behind a long row of them does not walk over all.
    letters = case before do {_, _, _, :joiner, _, letters} when (k &&& @zwj) != 0 -> letters; _ -> before end
    before2 = if marks and (k &&& 255) != 3 and ((k &&& @ignorable) == 0 or (k &&& @zwj) != 0), do: {i, g, l, if((k &&& @zwj) != 0, do: :joiner, else: first?(one, last)), (k &&& @multiplied) == 0 or part(one) == 0, letters}, else: before
    {w, x} = if f.early and (k &&& 255) == 3, do: {0, if(f.back, do: -w, else: 0)}, else: {w, 0}
    [{g, c, k, l, p, m, w, x, 0, nil, i, before} | place(rest, i + 1, one, before2, marks, f)]
  end
  # A mark hangs on the first piece of a letter that a lookup cut.
  defp first?(g, last) do
    (elem(g, 2) &&& @multiplied) == 0 or part(g) == 0 or last == nil or mark?(last) or (elem(last, 2) &&& @multiplied) == 0 or elem(last, 3) != elem(g, 3) or part(last) + 1 != part(g)
  end
  defp space(kind, w, f) do
    width = fn chars -> Enum.find_value(chars, w, &(f.cmap[&1] && elem(f.advances, f.cmap[&1]))) end
    case kind do
      17 -> div(f.upm * 4, 18)
      18 -> width.(?0..?9)
      19 -> width.([?., ?,])
      20 -> div(w, 2)
      n -> div(f.upm + div(n, 2), n)
    end
  end

  # Marks and characters with no picture take no room, and a mark moves with the glyph that it hangs on.
  defp finish(glyphs, f, native) do
    out = if Enum.all?(glyphs, &(elem(&1, 9) == nil and (elem(&1, 2) &&& 255) != 3 and (elem(&1, 2) &&& @ignorable) == 0)) do
      for {g, c, _, _, _, _, w, x, y, _, _, _} <- glyphs, do: {g, c, w, x, y}
    else
      glyphs = for {g, c, k, l, p, m, w, x, y, on, i, before} <- glyphs do
        cond do
          (k &&& @ignorable) != 0 -> {f.space, c, k, l, p, m, 0, 0, y, on, i, before}
          (k &&& 255) == 3 and not f.wide_marks -> {g, c, k, l, p, m, 0, if(f.back, do: x - w, else: x), y, on, i, before}
          true -> {g, c, k, l, p, m, w, x, y, on, i, before}
        end
      end
      hung(glyphs, native)
    end
    out = if native == :rtl, do: Enum.reverse(if(f.stretch, do: glyphs |> Enum.zip(out) |> stretch(f), else: out)), else: out
    if f.space, do: out, else: gone(out, [], nil)
  end
  # The line of the mark U+070F over the letters behind it, up to the end of the word. Its pieces have no width. Some repeat until the line is as long as the letters, and then they stand a bit over each other.
  # After `hb-ot-shaper-arabic.cc` of HarfBuzz, whose license is in registry/HARFBUZZ-LICENSE.txt. As there, a line has at most 256 pieces.
  # shortcut: only for Syriac. A mark of Arabic with such a line, such as U+0891, shows its pieces as they are. The same code can do them when `tables/5` gives Arabic the stage.
  defp stretch([], _), do: []
  defp stretch([{g, one} | rest], f) when (elem(g, 5) &&& @piece) == 0, do: [one | stretch(rest, f)]
  defp stretch(all, f) do
    {pieces, rest} = Enum.split_while(all, fn {g, _} -> (elem(g, 5) &&& @piece) != 0 end)
    pieces = for {g, one} <- pieces, id = elem(one, 0), do: {one, if(id < f.wide, do: elem(f.advances, id), else: 0), (elem(g, 5) &&& @repeats) != 0}
    letters = Enum.take_while(rest, fn {g, _} -> (elem(g, 5) &&& @piece) == 0 and ((elem(g, 5) &&& @ends) == 0 or (elem(g, 2) &&& @ignorable) != 0) end)
    {more, fixed} = Enum.split_with(pieces, &elem(&1, 2))
    {wide, n} = {Enum.sum_by(more, &elem(&1, 1)), length(more)}
    left = Enum.sum_by(letters, &elem(elem(&1, 1), 2)) - Enum.sum_by(fixed, &elem(&1, 1))
    copies = if wide > 0 and left > wide, do: div(left, wide) - 1, else: 0
    {copies, over, left} = if n > 0 and left > wide * (copies + 1) do
      too_long = (copies + 2) * wide - left
      if too_long > 0, do: {copies + 1, div(too_long, (copies + 1) * n), 0}, else: {copies + 1, 0, left}
    else
      {copies, 0, left}
    end
    copies = if n > 0, do: min(copies, div(max(256 - length(pieces), 0), n)), else: 0
    copies = if :atomics.sub_get(f.counts, 2, copies * n) < 0, do: 0, else: copies
    {line, _} = Enum.flat_map_reduce(pieces, div(left, 2), fn {one, w, repeats}, x ->
      Enum.map_reduce(0..if(repeats, do: copies, else: 0), x, fn i, x -> (x = x - w + if(i > 0, do: over, else: 0); {one |> put_elem(2, 0) |> put_elem(3, x), x}) end)
    end)
    line ++ stretch(rest, f)
  end
  # A font with no space can not show a glyph with no picture, so it goes. If no other glyph has its cluster, the one before it gets it when it is the lower one, and at the start the one after it.
  # `low` is the least such cluster since the last glyph that stays, and `nil` is more than each number.
  # It does the same as `delete_glyphs_inplace` in the source of HarfBuzz, `hb-buffer.cc`. Its license is in registry/HARFBUZZ-LICENSE.txt.
  defp gone([{nil, c, _, _, _} | rest], out, low), do: gone(rest, out, if(match?([{_, ^c, _, _, _} | _], rest), do: low, else: min(low, c)))
  defp gone([g | rest], [], low), do: ([g | rest] = same_cluster([g | rest], elem(g, 1), min(low, elem(g, 1))); gone(rest, [g], nil))
  defp gone(rest, [g | _] = out, low) when low < elem(g, 1), do: gone(rest, same_cluster(out, elem(g, 1), low), nil)
  defp gone([g | rest], out, _), do: gone(rest, [g | out], nil)
  defp gone([], out, _), do: Enum.reverse(out)
  defp hung(glyphs, native) do
    all = List.to_tuple(glyphs)
    # The width of all glyphs before each one.
    sums = glyphs |> Enum.map_reduce(0, &{&2, &2 + elem(&1, 6)}) |> elem(0) |> List.to_tuple()
    moved = Enum.reduce(glyphs, %{}, fn g, seen -> if elem(g, 9), do: moved(elem(g, 10), all, sums, native, seen), else: seen end)
    for {g, c, _, _, _, _, w, x, y, _, i, _} <- glyphs do
      {x, y} = Map.get(moved, i, {x, y})
      {g, c, w, x, y}
    end
  end
  # Where the glyph i goes with all that it hangs on. A chain that comes back to its start ends there.
  defp moved(i, all, sums, native, seen) when not is_map_key(seen, i) do
    g = elem(all, i)
    {x, y} = {elem(g, 7), elem(g, 8)}
    case elem(g, 9) do
      nil -> seen
      {how, j} ->
        # A mark hangs on a glyph before it, so only a line can come back.
        seen = moved(j, all, sums, native, if(how == :line, do: Map.put(seen, i, {x, y}), else: seen))
        {x2, y2} = Map.get(seen, j, {elem(elem(all, j), 7), elem(elem(all, j), 8)})
        w = if native == :rtl, do: elem(sums, i) - elem(sums, j) + elem(g, 6) - elem(elem(all, j), 6), else: elem(sums, j) - elem(sums, i)
        Map.put(seen, i, if(how == :mark, do: {x + x2 + w, y}, else: {x, y + y2}))
    end
  end
  defp moved(_, _, _, _, seen), do: seen

  @doc """
  True when a lookup of the plan can see the space. If it is false, the words of a text can be shaped one by one, and the whole has the same glyphs and places.
  """
  def space?(%{space: nil}), do: false
  # A space joins the syllables beside it.
  def space?(%{order: %{forms: true}}), do: true
  def space?(plan) do
    s = plan.space
    seen = &hit?(&1, &2, s)
    Enum.any?(for({l, _, _} <- plan.sub ++ plan.pos, do: l) ++ Map.values(plan.subs) ++ Map.values(plan.poss), fn {by, flag, set, _, tables} ->
      is_map_key(by, s) or Enum.any?(by, fn {_, list} -> Enum.any?(list, fn {i, e} -> elem(tables, i) == {:ligature} and Enum.any?(e, fn {parts, _} -> s in parts end) end) end) or
      Enum.any?(Tuple.to_list(tables), fn
        {:context, b, i, a, rules} ->
          skip?({s, 0, Map.get(plan.class, s, if(plan.classes, do: 0, else: 1))}, flag, set) or
          Enum.any?(rules, fn {_, list} -> Enum.any?(list, fn {back, input, ahead, _} -> Enum.any?(back, &seen.(&1, b)) or Enum.any?(input, &seen.(&1, i)) or Enum.any?(ahead, &seen.(&1, a)) end) end)
        {:reverse, back, ahead} -> Enum.any?(back ++ ahead, &seen.(&1, nil))
        {:pair, pairs, _} -> Enum.any?(pairs, fn {_, all} -> is_map_key(all, s) end)
        {:grid, classes, n2, w, f1, f2, grid} ->
          c = Map.get(classes, s, 0)
          c < n2 and w > 0 and Enum.any?(0..(byte_size(grid) - 1)//(n2 * w), &(value(grid, &1 + c * w, f1) != nil or (f2 != 0 and value(grid, &1 + (c + 1) * w - size(f2), f2) != nil)))
        {:cursive, exits} -> is_map_key(exits, s)
        _ -> false
      end)
    end)
  end
end
