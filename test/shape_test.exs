# The shaping of text with the font of the tests. The glyphs of a letter form have a character of their own in it, so no number of a glyph stands here.
Code.ensure_loaded?(Vole.Test.Fonts) || Code.require_file("support/fonts.ex", __DIR__)
defmodule Vole.ShapeTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Font, Test.Fonts, Text.Shape}

  setup_all do
    %{font: Font.load!(Path.join(__DIR__, "fonts/DejaVuSans.ttf"))}
  end
  defp glyphs(out), do: Enum.map(out, &{elem(&1, 0), elem(&1, 1)})

  test "a ligature, and a space that no lookup sees", %{font: f} do
    plan = Shape.plan(f, :Latn, :ltr)
    assert plan |> Shape.shape(~c"ffi a") |> glyphs() == [{f.cmap[0xFB03], 0}, {f.cmap[?\s], 3}, {f.cmap[?a], 4}]
    assert f |> Shape.plan(:Latn, :ltr, "en", [{"liga", false}]) |> Shape.shape(~c"fi") |> glyphs() == [{f.cmap[?f], 0}, {f.cmap[?i], 1}]
    refute Shape.space?(plan)
  end

  test "a mark stands on its letter and takes no room", %{font: f} do
    plan = Shape.plan(f, :Latn, :ltr)
    {a, below, wide} = {f.cmap[?a], f.cmap[0x316], elem(f.advances, f.cmap[?a])}
    # The mark moves back by the width of the letter. It belongs to the first character.
    assert [{^a, 0, ^wide, 0, 0}, {^below, 0, 0, x, _}, {_, 2, _, 0, 0}] = Shape.shape(plan, [?a, 0x316, ?b])
    assert x < 0
    # The font has this letter with its mark.
    assert plan |> Shape.shape([?a, 0x301]) |> glyphs() == [{f.cmap[0xE1], 0}]
  end

  test "a font with no space leaves out what has no picture, and its cluster goes to the glyph beside it", %{font: f} do
    plan = Shape.plan(%{f | cmap: Map.delete(f.cmap, 0x20)}, :Latn, :ltr)
    [a, b] = [f.cmap[?a], f.cmap[?b]]
    assert plan |> Shape.shape([0x2060, 0xFEFF, ?a, 0x200C, ?b]) |> glyphs() == [{a, 0}, {b, 4}]
    # From right to left the glyph before it has the higher cluster.
    f = %{f | cmap: Map.delete(f.cmap, 0x20)}
    [alef, bet] = [f.cmap[0x5D0], f.cmap[0x5D1]]
    assert f |> Shape.plan(:Hebr, :rtl) |> Shape.shape([0x5D0, 0x200C, 0x5D1]) |> glyphs() == [{bet, 1}, {alef, 0}]
  end

  test "the Thai vowel AM is a circle under the tone mark, and then the vowel AA" do
    path = Path.join(System.tmp_dir!(), "vole-thai-#{System.unique_integer([:positive])}.ttf")
    on_exit(fn -> File.rm(path) end)
    File.write!(path, Fonts.font("Made", [0xE01, 0xE32, 0xE33, 0xE49, 0xE4D]))
    f = Font.load!(path)
    assert f |> Shape.plan(:Thai, :ltr) |> Shape.shape([0xE01, 0xE49, 0xE33, 0xE01]) |> glyphs() == [{f.cmap[0xE01], 0}, {f.cmap[0xE4D], 0}, {f.cmap[0xE49], 0}, {f.cmap[0xE32], 0}, {f.cmap[0xE01], 3}]
  end

  # A letter, a sign that stands before it, or none, and a sign that stands after it or above it.
  @india [Deva: {0x915, 0x93F, 0x93E}, Beng: {0x995, 0x9BF, 0x9BE}, Guru: {0xA15, 0xA3F, 0xA3E}, Gujr: {0xA95, 0xABF, 0xABE}, Orya: {0xB15, 0xB47, 0xB3E}, Taml: {0xB95, 0xBC6, 0xBBE},
          Telu: {0xC15, nil, 0xC3E}, Knda: {0xC95, nil, 0xCBE}, Mlym: {0xD15, 0xD46, 0xD3E}]
  test "the signs of nine scripts of India stand before their letter, and one with no letter gets a dotted circle" do
    path = Path.join(System.tmp_dir!(), "vole-india-#{System.unique_integer([:positive])}.ttf")
    on_exit(fn -> File.rm(path) end)
    File.write!(path, Fonts.font("Made", [0x25CC | for({_, all} <- @india, c <- Tuple.to_list(all), c, do: c)]))
    f = Font.load!(path)
    for {script, {letter, front, later}} <- @india do
      shape = fn chars -> f |> Shape.plan(script, :ltr) |> Shape.shape(chars) |> glyphs() end
      # The sign and its letter are one cluster, and the next syllable starts with its own number.
      if front, do: assert shape.([letter, letter, front, letter]) == [{f.cmap[letter], 0}, {f.cmap[front], 1}, {f.cmap[letter], 1}, {f.cmap[letter], 3}]
      assert shape.([letter, later]) == [{f.cmap[letter], 0}, {f.cmap[later], 0}]
      assert shape.([later]) == [{f.cmap[0x25CC], 0}, {f.cmap[later], 0}]
    end
  end

  # Texts with the glyphs and places that HarfBuzz gives with this font: RA with a virama as a mark over the letter, half forms, letters below others, and signs before the letter.
  # In Thai and Lao the circle of the vowel AM stands under the tone mark. In Khmer RO goes to the front, and one vowel has a part on each side.
  # In Myanmar the vowel E and the medial RA stand before the letter, and a first NGA with a virama above it.
  @syllables [
    {:Deva, "hi", "र्कि", [{20, 0, 259, 0, 0}, {4, 0, 768, 0, 0}, {21, 0, 0, 0, 0}]},
    {:Deva, "hi", "स्तु", [{13, 0, 389, 0, 0}, {5, 2, 570, 0, 0}, {3, 2, 0, 0, 0}]},
    {:Deva, "hi", "क्षि", [{18, 0, 259, 0, 0}, {10, 0, 717, 0, 0}]},
    {:Deva, "hi", "न्त्रि", [{19, 0, 259, 0, 0}, {12, 0, 325, 0, 0}, {14, 0, 552, 0, 0}]},
    {:Beng, "bn", "র্কি", [{34, 0, 266, 0, 0}, {38, 0, 0, 424, -3}, {26, 0, 807, 0, 0}, {24, 0, 0, 0, 0}]},
    {:Beng, "bn", "স্তো", [{44, 0, 361, 0, 0}, {40, 0, 782, 0, 0}, {42, 0, 0, -781, 52}, {33, 0, 266, 0, 0}]},
    {:Beng, "bn", "ন্ত্র", [{39, 0, 613, 0, 0}, {43, 2, 0, -627, -136}]},
    {:Guru, "pa", "ਸਿੰ", [{49, 0, 259, 0, 0}, {48, 0, 596, 0, 0}, {52, 0, 0, 0, 0}]},
    {:Guru, "pa", "ਪ੍ਰੇ", [{46, 0, 593, 0, 0}, {53, 0, 0, 0, 0}, {50, 0, 0, 0, 0}]},
    {:Gujr, "gu", "ર્કિ", [{69, 0, 265, 0, 0}, {56, 0, 511, 0, 0}, {70, 0, 0, 0, 0}]},
    {:Gujr, "gu", "સ્ત", [{65, 0, 429, 0, 0}, {57, 2, 572, 0, 0}]},
    {:Gujr, "gu", "ક્ષિ", [{68, 0, 265, 0, 0}, {63, 0, 717, 0, 0}]},
    {:Orya, "or", "ର୍କି", [{73, 0, 752, 0, 0}, {82, 0, 0, -785, 0}]},
    {:Orya, "or", "କ୍ଷେ", [{77, 0, 534, 0, 0}, {81, 0, 785, 0, 0}]},
    {:Taml, "ta", "கொ", [{87, 0, 901, 0, 0}, {84, 0, 825, 0, 0}, {86, 0, 640, 0, 0}]},
    {:Taml, "ta", "க்ஷை", [{88, 0, 1160, 0, 0}, {91, 0, 1851, 0, 0}]},
    {:Telu, "te", "ర్కి", [{101, 0, 580, 0, 0}, {111, 0, 483, 0, 0}]},
    {:Telu, "te", "స్త్రీ", [{102, 0, 702, 0, 0}, {104, 0, 0, -1, 0}]},
    {:Knda, "kn", "ರ್ಕಿ", [{124, 0, 574, 0, 0}, {122, 0, 567, 0, 0}]},
    {:Knda, "kn", "ಕ್ಷೋ", [{127, 0, 574, 0, 0}, {117, 0, 746, 0, 0}, {121, 0, 408, 0, 0}]},
    {:Mlym, "ml", "ക്രോ", [{136, 0, 595, 0, 0}, {139, 0, 200, 0, 0}, {130, 0, 1038, 0, 0}, {134, 0, 504, 0, 0}]},
    {:Mlym, "ml", "ന്തി", [{140, 0, 1335, 0, 0}, {135, 0, 228, 0, 0}]},
    {:Thai, "th", "น้ำ", [{149, 0, 613, 0, 0}, {148, 0, 0, 0, 0}, {147, 0, 0, -29, 0}, {150, 0, 406, 0, 0}]},
    {:Thai, "th", "ที่", [{153, 0, 609, 0, 0}, {152, 0, 0, -3, 0}, {145, 0, 0, -3, 0}]},
    {:Laoo, "lo", "ນ້ຳ", [{157, 0, 614, 0, 0}, {164, 0, 0, -334, 0}, {158, 0, 324, 0, 0}]},
    {:Khmr, "km", "ស្ត្រី", [{179, 0, 287, 0, 0}, {171, 0, 928, 0, 0}, {178, 0, 0, 14, -26}, {173, 0, 0, -32, -29}]},
    {:Khmr, "km", "ក្រោ", [{174, 0, 288, 0, 0}, {179, 0, 287, 0, 0}, {180, 0, 924, 0, 0}]},
    {:Khmr, "km", "ធម៌", [{168, 0, 635, 0, 0}, {169, 1, 635, 0, 0}, {176, 1, 0, -45, -29}]},
    {:Mymr, "my", "ကြေ", [{196, 0, 618, 0, 0}, {190, 0, 229, 0, 0}, {183, 0, 1124, 0, 0}]},
    {:Mymr, "my", "င်္ဂါ", [{184, 0, 843, 0, 0}, {189, 0, 0, -179, 0}, {195, 0, 267, 0, 0}]},
    {:Mymr, "my", "န္တုံ့", [{204, 0, 90, 0, 0}, {194, 0, 630, 0, 0}, {193, 0, 0, 1, 0}, {197, 0, 0, 22, 0}, {203, 0, 469, 0, 0}, {205, 0, 0, 0, 0}]}
  ]
  test "syllables have the glyphs and places of HarfBuzz" do
    font = Font.load!(Path.join(__DIR__, "fonts/NotoSans-syllables.ttf"))
    for {script, lang, text, glyphs} <- @syllables do
      assert {text, font |> Shape.plan(script, :ltr, lang) |> Shape.shape(String.to_charlist(text))} == {text, glyphs}
    end
  end

  # The same for scripts of the Universal Shaping Engine: letters that join with U+200D, letters below others, signs before the letter or in two parts, and in Mongolian and N'Ko the forms of joined letters.
  # In the second Mongolian text a selector takes the last form of the letter before it.
  @universal [
    {:Sinh, "si", "ශ්‍රී", [{5, 0, 915, 0, 0}, {15, 0, 0, -865, 0}, {9, 0, 0, -748, 0}]},
    {:Sinh, "si", "ක්‍යෝ", [{10, 0, 631, 0, 0}, {2, 0, 1007, 0, 0}, {13, 0, 635, 0, 0}, {16, 0, 343, 0, 0}]},
    {:Sinh, "si", "ර්‍ක", [{2, 0, 1007, 0, 0}, {12, 0, 0, -640, 0}]},
    {:Tibt, "bo", "བསྒྲུབས", [{22, 0, 641, 0, 0}, {26, 1, 675, 0, 0}, {22, 5, 641, 0, 0}, {24, 6, 675, 0, 0}]},
    {:Tibt, "bo", "རྐྱེན", [{25, 0, 704, 0, 0}, {29, 0, 0, -599, 0}, {21, 4, 667, 0, 0}]},
    {:Java, "jv", "ꦏꦿꦺꦴ", [{43, 0, 677, 0, 0}, {46, 0, 1465, 0, 0}, {41, 0, 413, 0, 0}]},
    {:Java, "jv", "ꦤ꧀ꦠꦿꦶ", [{47, 0, 253, 0, 0}, {40, 0, 989, 0, 0}, {42, 0, 0, -71, 10}]},
    {:Bali, "ban", "ᬓ᭄ᬭᭀ", [{56, 0, 523, 0, 0}, {62, 0, 1471, 0, 0}, {54, 0, 552, 0, 0}]},
    {:Bali, "ban", "ᬲ᭄ᬢᬶ", [{53, 0, 982, 0, 0}, {60, 0, 0, 0, 0}, {55, 0, 0, 0, 0}]},
    {:Mong, "mn", "ᠮᠣᠩᠭᠣᠯ", [{107, 0, 492, 0, 0}, {94, 1, 573, 0, 0}, {97, 2, 1142, 0, 0}, {94, 4, 573, 0, 0}, {109, 5, 383, 0, 0}]},
    {:Mong, "mn", "ᠪᠢᠴᠢᠭ᠋", [{100, 0, 917, 0, 0}, {111, 2, 530, 0, 0}, {92, 3, 361, 0, 0}, {104, 4, 663, 0, 0}, {86, 4, 0, 0, 0}]},
    {:Nkoo, "nqo", "ߒߞߏ", [{120, 2, 551, 0, 0}, {122, 1, 544, 0, 0}, {121, 0, 685, 0, 0}]},
    {:Nkoo, "nqo", "ߞߊ߲߫", [{117, 1, 0, 136, 0}, {118, 1, 0, 195, 0}, {119, 1, 265, 0, 0}, {123, 0, 544, 0, 0}]}
  ]
  test "syllables of the Universal Shaping Engine have the glyphs and places of HarfBuzz" do
    font = Font.load!(Path.join(__DIR__, "fonts/NotoSans-universal.ttf"))
    for {script, lang, text, glyphs} <- @universal do
      assert {text, font |> Shape.plan(script, if(script == :Nkoo, do: :rtl, else: :ltr), lang) |> Shape.shape(String.to_charlist(text))} == {text, glyphs}
    end
  end

  # In Syriac: the forms of Alaph (behind Dalath, behind another letter that does not join on, between two letters, before a letter, at the end), marks out of their order, a letter with U+200D, and the line of U+070F over a word.
  @syriac [
    {:Syrc, "syr", "ܕܐ", [{4, 1, 930, 0, 0}, {13, 0, 539, 0, 0}]},
    {:Syrc, "syr", "ܘܐ", [{5, 1, 930, 0, 0}, {14, 0, 610, 0, 0}]},
    {:Syrc, "syr", "ܒܐܒ", [{8, 2, 958, 0, 0}, {25, 1, 986, 0, 0}, {10, 0, 655, -75, 0}]},
    {:Syrc, "syr", "ܘܐܒ", [{8, 2, 958, 0, 0}, {3, 1, 930, 0, 0}, {14, 0, 525, -85, 0}]},
    {:Syrc, "syr", "ܫܒܐ", [{24, 2, 986, 0, 0}, {9, 1, 665, -75, 0}, {17, 0, 739, 0, 0}]},
    {:Syrc, "syr", "ܒ\u0308\u0323\u0654", [{21, 0, 0, 572, 165}, {19, 0, 0, 570, -23}, {20, 0, 0, 460, -97}, {8, 0, 958, 0, 0}]},
    {:Syrc, "syr", "ܓ\u200D", [{1, 0, 0, 0, 0}, {12, 0, 718, 0, 0}]},
    {:Syrc, "syr", "ܘ\u070Fܘܐܒ.ܒ", [{8, 6, 958, 0, 0}, {22, 5, 266, 0, 0}, {8, 4, 958, 0, 0}, {3, 3, 930, 0, 0}, {14, 2, 525, -85, 0}, {27, 1, 0, -2416, 0}, {29, 1, 0, -2090, 0}, {29, 1, 0, -1884, 0}, {29, 1, 0, -1678, 0}, {28, 1, 0, -1443, 0}, {29, 1, 0, -973, 0}, {29, 1, 0, -767, 0}, {29, 1, 0, -561, 0}, {26, 1, 0, -326, 0}, {14, 0, 610, 0, 0}]}
  ]
  test "the letters of Syriac have the glyphs and places of HarfBuzz" do
    font = Font.load!(Path.join(__DIR__, "fonts/NotoSans-syriac.ttf"))
    for {script, lang, text, glyphs} <- @syriac do
      assert {text, font |> Shape.plan(script, :rtl, lang) |> Shape.shape(String.to_charlist(text))} == {text, glyphs}
    end
    # A font with rules for all scripts only gets no forms, as in HarfBuzz.
    font = update_in(font.tables["GSUB"], &String.replace(&1, "syrc", "syrx"))
    assert font |> Shape.plan(:Syrc, :rtl) |> Shape.shape([0x712, 0x710]) |> glyphs() == [{font.cmap[0x710], 1}, {font.cmap[0x712], 0}]
  end

  # A font with KA, SSA, the virama, the sign I and a zero. With a table GSUB it is one for the new way of Devanagari.
  defp devanagari do
    {:ok, f} = Font.load({:bytes, Fonts.font("Made", [0x30, 0x25CC, 0x915, 0x937, 0x93F, 0x94D])})
    f
  end
  defp devanagari(tag, lookups), do: put_in(devanagari().tables["GSUB"], String.replace(Fonts.rules(tag, lookups), "DFLT", "dev2"))

  test "the order of syllables counts the rules that it asks, and a font with too many has no order" do
    f = devanagari()
    [ka, ssa, i, virama] = for c <- [0x915, 0x937, 0x93F, 0x94D], do: f.cmap[c]
    # Lookups with one ligature of KA and SSA in 200 parts, so no question about KA and the virama has the answer yes.
    one = <<1::16, 8::16, 1::16, 14::16, 1::16, 1::16, ka::16, 1::16, 4::16, ssa::16, 2::16, ssa::16>>
    chars = for _ <- 1..200, c <- [0x915, 0x94D, 0x915, 0x93F], do: c
    shape = fn n -> devanagari("blwf", for(_ <- 1..n, do: {4, 0, List.duplicate(one, 200)})) |> Shape.plan(:Deva, :ltr) |> Shape.shape(chars) |> Enum.take(4) |> Enum.map(&elem(&1, 0)) end
    assert capture_log(fn -> assert shape.(1) == [ka, virama, i, ka] end) == ""
    assert capture_log(fn -> assert shape.(30) == [ka, virama, ka, i] end) =~ "too much work"
  end

  test "a feature of the syllables that is off has no lookup to ask" do
    f = devanagari()
    [ka, i] = for c <- [0x915, 0x93F], do: f.cmap[c]
    for tag <- ~w(rphf pref blwf pstf vatu) do
      f = devanagari(tag, [{1, 0, [<<1::16, 6::16, 0::16, 1::16, 1::16, f.cmap[0x94D]::16>>]}])
      assert f |> Shape.plan(:Deva, :ltr, nil, [{tag, false}]) |> Shape.shape([0x915, 0x93F]) |> glyphs() == [{i, 0}, {ka, 0}]
    end
  end

  test "a letter that stays whole shows its parts when the font has only those" do
    {:ok, f} = Font.load({:bytes, Fonts.font("Made", [0x9A1, 0x9BC])})
    assert f |> Shape.plan(:Beng, :ltr) |> Shape.shape([0x9DC]) |> glyphs() == [{f.cmap[0x9A1], 0}, {f.cmap[0x9BC], 0}]
    {:ok, f} = Font.load({:bytes, Fonts.font("Made", [0x9A1, 0x9BC, 0x9DC])})
    assert f |> Shape.plan(:Beng, :ltr) |> Shape.shape([0x9DC]) |> glyphs() == [{f.cmap[0x9DC], 0}]
  end

  test "a character with a selector keeps its kind in a syllable" do
    f = devanagari()
    f = %{f | variants: %{{0x30, 0xFE00} => f.cmap[0x30], {0x915, 0xFE00} => f.cmap[0x937]}}
    shape = fn chars -> f |> Shape.plan(:Deva, :ltr) |> Shape.shape(chars) |> glyphs() end
    [zero, ka, ssa, i] = for c <- [0x30, 0x915, 0x937, 0x93F], do: f.cmap[c]
    # The feature `init` asks for the character before a sign at the start of a syllable.
    assert shape.([0x30, 0xFE00, 0x915, 0x93F]) == [{zero, 0}, {i, 2}, {ka, 2}]
    assert shape.([0x915, 0xFE00, 0x93F]) == [{i, 0}, {ssa, 0}]
  end

  test "the letters of an Arabic word join, and the last one comes first", %{font: f} do
    out = f |> Shape.plan(:Arab, :rtl, "ar") |> Shape.shape([0x628, 0x64A, 0x62A])
    assert glyphs(out) == [{f.cmap[0xFE96], 2}, {f.cmap[0xFEF4], 1}, {f.cmap[0xFE91], 0}]
  end

  # A table GSUB with 100 lookups in the feature `ccmp`, which are all the same one.
  defp gsub(type, part, n \\ 1) do
    <<1::16, 0::16, 10::16, 30::16, 242::16, 1::16, "DFLT", 8::16, 4::16, 0::16, 0::16, 0xFFFF::16, 1::16, 0::16, 1::16, "ccmp", 8::16, 0::16, 100::16>> <>
      for(i <- 0..99, into: <<>>, do: <<i::16>>) <> <<100::16>> <> :binary.copy(<<202::16>>, 100) <> <<type::16, 0::16, n::16, 6 + 2 * n::16>> <> part
  end

  test "a rule that adds glyphs without an end stops, with one line in the log", %{font: f} do
    a = f.cmap[?a]
    more = gsub(2, <<1::16, 8::16, 1::16, 14::16, 1::16, 1::16, a::16, 3::16, a::16, a::16, a::16>>)
    plan = Shape.plan(put_in(f.tables["GSUB"], more), :Latn, :ltr)
    log = capture_log(fn -> assert length(Shape.shape(plan, ~c"aaaa")) in 100..(4 + 4 * 64 + 1024) end)
    assert log =~ "too much work"
    assert capture_log(fn -> Shape.shape(plan, ~c"aaaa") end) == ""
  end

  test "a wrong table leaves the letters as they are", %{font: f} do
    plain = [{f.cmap[?f], 0}, {f.cmap[?i], 1}]
    shape = fn table -> put_in(f.tables["GSUB"], table) |> Shape.plan(:Latn, :ltr) |> Shape.shape(~c"fi") |> glyphs() end
    # A coverage that is out of the file, then a table that is cut off.
    assert shape.(gsub(1, <<1::16, 0xFFFF::16, 1::16>>)) == plain
    assert capture_log(fn -> assert shape.(binary_part(f.tables["GSUB"], 0, 20)) == plain end) =~ "wrong or cut off"
    # One lookup with two kinds of parts: one from the end of the text, and one that changes a glyph.
    [i, x] = [f.cmap[?i], f.cmap[?x]]
    first = <<1::16, 8::16, 8::32, 1::16, 10::16, 0::16, 0::16, 0::16, 1::16, 1::16, i::16>>
    assert shape.(gsub(7, <<10 + byte_size(first)::16>> <> first <> <<1::16, 1::16, 8::32, 1::16, 6::16, x - i::16, 1::16, 1::16, i::16>>, 2)) == plain
  end

  # A walk with no end takes all memory, so it runs in a process with a limit.
  defp held(fun) do
    {pid, ref} = :erlang.spawn_opt(fn -> exit({:done, fun.()}) end, [:monitor, max_heap_size: %{size: 5_000_000, kill: true, error_logger: false}])
    receive do
      {:DOWN, ^ref, _, _, {:done, answer}} -> answer
      {:DOWN, ^ref, _, _, why} -> why
    after 10_000 -> Process.exit(pid, :kill); :no_end
    end
  end
  # A part of a lookup that joins the end of the glyph x with the start of the glyph y.
  defp join(x, y) do
    [{a, one}, {b, two}] = Enum.sort([{x, <<0::16, 22::16>>}, {y, <<22::16, 0::16>>}])
    <<1::16, 14::16, 2::16>> <> one <> two <> <<1::16, 2::16, a::16, b::16, 1::16, 5::16, 7::16>>
  end
  defp stand(mark, on), do: <<1::16, 12::16, 18::16, 1::16, 24::16, 36::16, 1::16, 1::16, mark::16, 1::16, 1::16, on::16, 1::16, 0::16, 6::16, 1::16, 5::16, 5::16, 1::16, 4::16, 1::16, 9::16, 9::16>>

  @tag :capture_log
  test "letters and marks that hang on each other in a circle", %{font: f} do
    [a, b, c, d] = for ch <- ~c"abcd", do: f.cmap[ch]
    f = %{f | class: Map.merge(f.class, %{b => 3, d => 3})}
    shape = fn lookups, text -> held(fn -> put_in(f.tables["GPOS"], Fonts.rules("mark", lookups)) |> Shape.plan(:Latn, :ltr) |> Shape.shape(text) |> glyphs() end) end
    # The letter a hangs on the mark b, and b stands on a.
    one = [{3, 1, [join(a, b)]}, {3, 0, [join(b, c)]}, {4, 0, [stand(b, a)]}]
    assert shape.(one, ~c"abc") == [{a, 0}, {b, 1}, {c, 2}]
    assert shape.(one, ~c"ab") == [{a, 0}, {b, 1}]
    # a on b on c on a, where the last lookup does not see the mark b. The mark d stands on c.
    three = [{3, 1, [join(a, b)]}, {3, 1, [join(b, c)]}, {3, 8, [join(a, c)]}, {4, 0, [stand(d, c)]}, {3, 1, [join(a, b)]}]
    assert shape.(three, ~c"abcd") == [{a, 0}, {b, 1}, {c, 2}, {d, 3}]
    # The same circle turns around for a new letter.
    assert shape.(Enum.take(three, 3) ++ [{3, 9, [join(c, a)]}], ~c"abca") == [{a, 0}, {b, 1}, {c, 2}, {a, 3}]
  end

  test "a coverage or a class table that is wrong at its end counts too", %{font: f} do
    ranges = <<2::16, 20_000::16>> <> for(i <- 1..20_000, into: <<>>, do: <<i::16, i::16, 0::16>>)
    wrong = binary_part(ranges, 0, byte_size(ranges) - 6) <> <<1::16, 1::16, 0::16>>
    for {table, type, part} <- [{"GSUB", 1, <<1::16, 6::16, 1::16>>}, {"GPOS", 2, <<2::16, 0::16, 0::16, 0::16, 16::16, 16::16, 1::16, 1::16>>}] do
      # 60 parts at one place.
      head = Fonts.rules("mark", [{type, 0, []}])
      rules = binary_part(head, 0, byte_size(head) - 2) <> <<60::16>> <> :binary.copy(<<126::16>>, 60) <> part <> wrong
      assert capture_log(fn -> %{f | tables: Map.put(f.tables, table, rules)} |> Shape.plan(:Latn, :ltr) end) =~ "too much memory"
    end
  end

  test "a class table whose groups are all one glyph counts by its groups", %{font: f} do
    # 30 parts at one place, each with 50,000 groups of the glyph 5.
    head = Fonts.rules("ccmp", [{5, 0, []}])
    rules = binary_part(head, 0, byte_size(head) - 2) <> <<30::16>> <> :binary.copy(<<66::16>>, 30) <> <<2::16, 8::16, 14::16, 0::16, 1::16, 1::16, 5::16, 2::16, 50_000::16>> <> :binary.copy(<<5::16, 5::16, 1::16>>, 50_000)
    assert capture_log(fn -> put_in(f.tables["GSUB"], rules) |> Shape.plan(:Latn, :ltr) end) =~ "too much memory"
  end

  test "a table kern with no pairs is no lookup", %{font: f} do
    empty = <<16::32, 0, 0, 0::16, 0::64>>
    kern = <<1::16, 0::16, 1001::32>> <> :binary.copy(empty, 500) <> <<22::32, 0, 0, 0::16, 1::16, 0::48, f.cmap[?a]::16, f.cmap[?b]::16, 40::16>> <> :binary.copy(empty, 500)
    plan = %{f | tables: f.tables |> Map.delete("GPOS") |> Map.put("kern", kern)} |> Shape.plan(:Latn, :ltr)
    assert length(plan.pos) == 1
  end

  test "a ligature that is cut and made again has a size with an end", %{font: f} do
    a = f.cmap[?a]
    f = %{f | class: Map.put(f.class, a, 2)}
    cut = {2, 0, [<<1::16, 8::16, 1::16, 14::16, 1::16, 1::16, a::16, 2::16, a::16, a::16>>]}
    join = {4, 0, [<<1::16, 8::16, 1::16, 14::16, 1::16, 1::16, a::16, 1::16, 4::16, a::16, 2::16, a::16>>]}
    rules = Fonts.rules("ccmp", for(_ <- 1..500, one <- [join, cut], do: one) |> Enum.take(999))
    plan = put_in(f.tables["GSUB"], rules) |> Shape.plan(:Latn, :ltr)
    me = self()
    :erlang.trace(me, true, [:call, tracer: spawn(fn -> tell(me) end)])
    :erlang.trace_pattern({Shape, :finish, 3}, true, [:local])
    assert plan |> Shape.shape(~c"aa") |> glyphs() == [{a, 0}]
    :erlang.trace(me, false, [:call])
    :erlang.trace_pattern({Shape, :finish, 3}, false, [:local])
    assert_receive {:glyphs, [glyph]}
    assert elem(glyph, 4) in -255..-2
  end
  defp tell(to), do: receive(do: ({:trace, _, :call, {_, _, [glyphs | _]}} -> send(to, {:glyphs, glyphs})))
end
