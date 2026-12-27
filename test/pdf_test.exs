# The files with paths. No card and no other program is needed.
Process.whereis(ExUnit.Server) || ExUnit.start()

defmodule PdfTest do
  use ExUnit.Case, async: true

  alias Vole.Font
  alias Vole.Font.Subset
  @black "000000"
  @font Path.join(__DIR__, "fonts/DejaVuSans.ttf")
  defp page(items, opts \\ []), do: Vole.pdf([{items, {200, 100}}], opts)
  # All packed parts of a file, one after the other.
  defp open(bytes), do: for([_, at] <- Regex.scan(~r/stream\n()/, bytes, return: :index), {from, _} = at, binary_part(bytes, from - 10, 3) != "end", into: "", do: unpack(binary_part(bytes, from, byte_size(bytes) - from)))
  defp unpack(bytes) do
    z = :zlib.open()
    :zlib.inflateInit(z)
    IO.iodata_to_binary(:zlib.inflate(z, bytes))
  end

  test "a path stands at its place, and y goes up" do
    bytes = page([{:group, [at: {10, 20}], [{:path, [from: {0, 0}, line: {5, 0}, line: {0, 5}, close: true], fill: "ff0000", scale: 2}]}])
    assert open(bytes) == "q 1 0 0 rg 10 80 m 20 80 l 10 70 l h f Q\n"
    assert bytes == page([{:group, [at: {10, 20}], [{:path, [from: {0, 0}, line: {5, 0}, line: {0, 5}, close: true], fill: "ff0000", scale: 2}]}])
  end

  test "a stroke keeps its ends, corners and dashes" do
    line = {:path, [from: {0, 0}, line: {50, 0}], stroke: {4, @black, cap: :round, join: :bevel, dash: [3], offset: -1}}
    assert open(page([line])) =~ "4 w 1 J 2 j 4 M [3 3] 5 d 1 0 0 -1 0 100 cm 0 0 m 50 0 l S Q"
    # Two kinds of ends are an outline.
    assert open(page([{:path, [from: {0, 0}, line: {50, 0}], stroke: {4, @black, end_cap: :round}}])) =~ ~r/f Q\n$/
  end

  test "the table of the file has the place of each object" do
    bytes = page([{:group, [opacity: 0.5], [{:circle, 50, 50, 20, fill: "ff000080"}]}])
    [_, at] = Regex.run(~r/startxref\n(\d+)\n%%EOF\n$/, bytes)
    assert <<"xref\n0 ", table::binary>> = binary_part(bytes, String.to_integer(at), byte_size(bytes) - String.to_integer(at))
    for {[_, at], n} <- ~r/(\d{10}) 00000 n/ |> Regex.scan(table) |> Enum.with_index(1), do: assert binary_part(bytes, String.to_integer(at), byte_size("#{n} 0 obj")) == "#{n} 0 obj"
  end

  test "a title of a stranger stays a title" do
    bytes = page([], title: ") >> /OpenAction (é\n", author: "endobj", lang: "en-US", date: ~U[2026-01-02 03:04:05Z])
    assert bytes =~ "/Title <FEFF0029"
    refute bytes =~ "OpenAction"
    assert bytes =~ "/CreationDate (D:20260102030405Z)"
    for wrong <- [[title: <<255>>], [lang: 5], [date: "now"], [color: 1]], do: assert_raise(ArgumentError, fn -> page([], wrong) end)
  end

  # The place and the address of each link, as they stand in the file.
  defp links(bytes), do: for([_, rect, url] <- Regex.scan(~r|/Subtype /Link /Rect \[([^]]*)\] /Border \[0 0 0\] /A << /S /URI /URI \((.*)\) >> >>|, bytes), do: {rect, url})

  test "a link has its place with y up, and its address stays one address" do
    square = {:rect, 0, 0, 20, 10, fill: @black}
    # A turn of a quarter around {50, 40}.
    turned = [at: {50, 40}, turn: :math.pi() / 2]
    bad = ~s|https://example.org/a)>>\\(b"c|
    bytes = page([{:group, [link: bad] ++ turned, [square]}, {:group, [link: {"mailto:a@example.org", {0, 0, 10, 5}}] ++ turned, []}])
    assert links(bytes) == [{"40 40 50 60", ~S|https://example.org/a\)>>\\\(b"c|}, {"45 50 50 60", "mailto:a@example.org"}]
    [_, list] = Regex.run(~r|/Annots \[([^]]*)\]|, bytes)
    assert [a, b] = Regex.scan(~r/(\d+) 0 R/, list, capture: :all_but_first)
    for [n] <- [a, b], do: assert(bytes =~ "\n#{n} 0 obj\n<< /Type /Annot ")
    # The items are those without a link.
    assert open(page([{:group, [link: bad] ++ turned, [square]}])) == open(page([{:group, turned, [square]}]))
    # It ends at the page, and one beside it, an empty one and one with the width 0 are none. In a group that is a picture of its own, it is on the page too.
    link = &{:group, [link: &1], [&2]}
    assert links(page([{:group, [opacity: 0.5], [link.("https://a", {:rect, -5, -5, 20, 20, fill: @black}), link.("https://b", {:rect, 300, 0, 9, 9, fill: @black})]}, {:group, [link: "https://c"], []}, link.({"https://d", {5, 5, 0, 9}}, square)])) == [{"0 85 15 100", "https://a"}]
    # What a clip cuts away is no place to click, also with a clip around the link, and a clip beside the items leaves none.
    large = {:rect, -500, -500, 1000, 1000, fill: @black}
    cut = &{:group, [clip: {:rect, 0, 0, 60, 40}, link: &1, at: &2], [large]}
    assert links(page([cut.("https://a", {10, 0}), {:group, [clip: {:rect, 10, 10, 20, 20, radius: 10}], [link.("https://b", large)]}, {:group, [clip: {:rect, 0, 0, 9, 9}, link: "https://c"], [{:rect, 20, 0, 9, 9, fill: @black}]}])) ==
      [{"10 60 70 100", "https://a"}, {"10 70 30 90", "https://b"}]
    # Each page has its own.
    pages = Vole.pdf([{[link.("https://a", square)], {200, 100}}, {[square], {200, 100}}, {[link.("https://b", square)], {200, 50}}])
    assert links(pages) == [{"0 90 20 100", "https://a"}, {"0 40 20 50", "https://b"}]
    assert length(Regex.scan(~r|/Annots|, pages)) == 2
    for wrong <- ["javascript:alert(1)", "https://a b"], do: assert_raise(ArgumentError, ~r/URI.encode/, fn -> page([link.(wrong, square)]) end)
    assert_raise ArgumentError, ~r/another link/, fn -> page([link.("https://a", link.("https://b", square))]) end
  end

  test "an item that a file cannot have raises with its name and the reason" do
    rect = {:rect, 0, 0, 9, 9, fill: @black}
    sweep = {:gradient, {:sweep, {0, 0}, 0}, [{0, @black}, {1, "ffffff"}], []}
    for {item, why} <- [{{:wave, 0, 0, 50, @black, []}, ":wave"}, {{:group, [filter: [blur: 3]], [rect]}, "filter:"}, {{:group, [behind: {:blur, 3}], [rect]}, "behind:"}, {{:group, [blend: :xor], [rect]}, "blend: :xor"},
          {{:rect, 0, 0, 9, 9, fill: sweep}, "around a point"}, {{:rect, 0, 0, 9, 9, fill: @black, shadow: [{{0, 1}, 2, @black}]}, "shadow:"}, {{:triangles, [{{0, 0}, "ff000080"}, {{9, 0}, @black}, {{0, 9}, @black}], []}, "clear in part"},
          {{:rect, 0, 0, 9000, 9, fill: {:gradient, {:line, {0, 0}, {1, 0}}, [{0, @black}, {1, "ffffff"}], extend: :repeat}}, "9000 times"}] do
      assert Exception.message(assert_raise(ArgumentError, fn -> page([item]) end)) =~ why
    end
    # A wrong item raises as in a picture.
    assert_raise ArgumentError, ~r/not an item/, fn -> page([{:square, 1}]) end
    assert_raise ArgumentError, ~r/not a color/, fn -> page([{:rect, 0, 0, 9, 9, fill: "red"}]) end
    for pages <- [[], [{[], {0, 5}}], [{[], {5, 20_000}}], nil], do: assert_raise(ArgumentError, fn -> Vole.pdf(pages) end)
  end

  test "a gradient in OKLab has few stops, so it can repeat in a file" do
    fill = fn from, to -> {:gradient, {:line, {0, 0}, {1, 0}}, [{0, from}, {1, to}], extend: :repeat, mix: :oklab} end
    for {wide, from, to} <- [{300, @black, "ffffff"}, {100, "0000ff", "ffff00"}], do: assert(page([{:rect, 0, 0, wide, 9, fill: fill.(from, to)}]) =~ "/ShadingType 2")
    svg = Vole.svg([{:rect, 0, 0, 9, 9, fill: fill.("0000ff", "ffff00")}], {10, 10})
    assert length(String.split(svg, "<stop ")) in 10..34
  end

  test "a path that comes too often raises before the memory is full" do
    path = Vole.Path.points(for i <- 0..4000, do: {i / 100, rem(i, 7)})
    places = for i <- 1..100_000, do: {i / 1000, 0}
    assert_raise ArgumentError, ~r/too much memory|asks too much/, fn -> page([{:many, {:path, path, fill: @black}, places, []}]) end
  end

  # The new font as `Vole.Font` reads it. A PDF needs no table with the characters, but that does.
  defp again(font, glyphs) do
    cmap = <<0::16, 1::16, 3::16, 10::16, 12::32, 12::16, 0::16, 28::32, 0::32, 1::32, 65::32, 65::32, 0::32>>
    {:ok, new} = Font.load({:bytes, font |> Subset.tables(glyphs) |> Map.put("cmap", cmap) |> Subset.file()})
    new
  end

  test "a new font has the outlines and widths of the glyphs that a file needs, and no others" do
    font = Font.load!(@font)
    face = hd(Vole.Text.font!(@font).faces)
    # The last one is made of two others in the old font.
    glyphs = for ch <- ~c"A g8é", into: %{}, do: (g = Font.gid(font, ch); {bytes, _} = Subset.glyph(Vole.Letters.path({face, 20, g}).steps, 20, 2048); {g, bytes})
    new = again(font, glyphs)
    assert new.glyphs == Enum.max(Map.keys(glyphs)) + 1
    spots = fn font, g -> font |> Font.outline(g) |> Enum.concat() |> Enum.map(fn {x, y} -> {round(x), round(y)} end) |> Enum.sort() end
    for {g, _} <- glyphs, do: assert {spots.(new, g), Font.advance(new, g)} == {spots.(font, g), Font.advance(font, g)}
    assert {Font.outline(new, Font.gid(font, ?B)), Font.advance(new, Font.gid(font, ?B))} == {[], 0.0}
  end

  test "a cubic curve and a glyph that is too large" do
    font = Font.load!(@font)
    # An egg of the size 1, with y down.
    {p, c, d} = {{0.1, 0}, {0.1, -0.9}, {0.9, -1.1}}
    {bytes, {l, t, r, b}} = Subset.glyph([from: p, curve: {c, d, {0.9, 0}}, close: true], 1, 2048)
    points = font |> again(%{3 => bytes}) |> Font.outline(3) |> Enum.concat()
    curve = for i <- 0..2000, t = i / 2000, u = 1 - t, do: {2048 * (0.1 * u * u * u + 0.3 * u * u * t + 2.7 * u * t * t + 0.9 * t * t * t), 2048 * (2.7 * u * u * t + 3.3 * u * t * t)}
    for {x, y} <- points, do: assert(curve |> Enum.map(fn {a, b} -> abs(a - x) + abs(b - y) end) |> Enum.min() < 3)
    assert {l, r, b} == {205 / 2048, 1843 / 2048, 0.0} and t < -0.7
    assert Subset.glyph([from: {0, 0}, line: {20, 0}, line: {0, 1}, close: true], 1, 2048) == :large
    assert Subset.glyph([], 1, 2048) == {"", nil}
  end

  test "a text is text with a part of its font, and needs no process" do
    font = Vole.Text.font!(@font)
    a = {:text, 10, 40, 20, @black, "AVA (office) \\ x\u0302 ) Tj ET", [font: font]}
    b = {:layout, 10, 50, Vole.Text.layout("one two", font: font, size: 10, width: 30, spans: [{0, 3, back: "ffff00", line: :under}, {4, 7, line: :through, color: "ff0000"}]), @black, []}
    refute Process.whereis(Vole)
    bytes = Vole.pdf([{[a, b], {200, 100}}, {[a], {200, 100}}])
    refute Process.whereis(Vole)
    assert bytes == Vole.pdf([{[a, b], {200, 100}}, {[a], {200, 100}}])
    # Both pages have the same font, and it has a name with six letters.
    assert [[_, name]] = Regex.scan(~r|FontDescriptor /FontName /([A-Z]{6}\+DejaVuSans) |, bytes)
    assert length(String.split(bytes, "/BaseFont /" <> name <> " ")) == 3
    page = open(bytes)
    # The words of the text stand in the file only as numbers of glyphs.
    refute page =~ "office"
    # The color behind, the line under, the letters, the line through.
    assert Regex.scan(~r/(1 1 0|0 0 0|1 0 0) rg (BT)?/, page) |> Enum.map(&Enum.drop(&1, 1)) |> Enum.drop(1) |> Enum.take(5) == [["1 1 0"], ["0 0 0"], ["0 0 0", "BT"], ["1 0 0", "BT"], ["1 0 0"]]
    # A letter with a mark has both characters, and the mark none.
    assert page =~ "/ActualText <FEFF00780302> >> BDC [" and page =~ "/ActualText <FEFF> >> BDC"
  end

  test "a glyph that stands for other characters in two places" do
    # The space with no break has the glyph of the space in this font.
    font = Font.load!(@font)
    font = Vole.Text.Runs.own(%{font | cmap: Map.put(font.cmap, 0xA0, Font.gid(font, ?\s))})
    page = open(page([{:text, 10, 40, 20, @black, "a b\u00A0c", [font: font]}]))
    assert length(String.split(page, "/ActualText <FEFF00A0> >> BDC")) == 2
    assert page =~ "<0003> <0020>"
  end

  test "fonts: names the fonts, and a font can say no" do
    assert open(Vole.pdf([{[{:text, 10, 40, 20, @black, "Hi", font: :own}], {99, 99}}], fonts: %{own: @font})) =~ " BT /F"
    font = Font.load!(@font)
    <<_::16, r::binary-6, _::16, more::binary>> = font.tables["OS/2"]
    closed = Vole.Text.Runs.own(put_in(font.tables["OS/2"], <<4::16, r::binary, 2::16, more::binary>>))
    assert_raise ArgumentError, ~r/must not be embedded/, fn -> page([{:text, 10, 40, 20, @black, "Hi", [font: closed]}]) end
    # A clear text writes nothing.
    assert open(page([{:text, 10, 40, 20, "00000000", "Hi", [font: closed]}])) == ""
  end

  # ---- Emoji

  @emoji "\u{1F600}"
  defp emoji(name), do: Vole.Text.font!([@font, Path.join(__DIR__, "fonts/NotoColorEmoji-#{name}.ttf")])
  # DejaVu Sans with one picture of COLR 1, for the full block. The colors are red, green, blue, and half of blue.
  defp painted(paint), do: Vole.Text.Runs.own(colored(paint))
  defp colored(paint) do
    font = Font.load!(@font)
    colors = <<0, 0, 255, 255, 0, 255, 0, 255, 255, 0, 0, 255, 255, 0, 0, 128>>
    colr = <<1::16, 0::80, 0::16, 34::32, 0::32, 0::32, 0::64, 1::32, Font.gid(font, 0x2588)::16, 10::32, paint::binary>>
    %{font | tables: Map.merge(font.tables, %{"COLR" => colr, "CPAL" => <<0::16, 4::16, 1::16, 4::16, 14::32, 0::16, colors::binary>>})}
  end
  defp glyph(paint), do: <<10, 6::24, Font.gid(Font.load!(@font), 0x2588)::16, paint::binary>>
  defp mix(source, mode, below), do: <<32, 8::24, mode, 8 + byte_size(source)::24, source::binary, below::binary>>
  defp block(paint, color \\ @black), do: page([{:text, 10, 60, 32, color, "\u2588", font: painted(paint)}])

  test "an emoji of paints is one form for all places and sizes, and one of pixels is one image" do
    refute Process.whereis(Vole)
    for {name, kind} <- [{"paints", "/BBox [-256 -256 "}, {"pictures", "/ColorSpace /DeviceRGB /Interpolate true /SMask"}] do
      items = [{:text, 10, 40, 20, @black, "a#{@emoji}b#{@emoji}", font: emoji(name)}, {:text, 10, 80, 12, "00000080", @emoji, font: emoji(name)}]
      bytes = Vole.pdf([{items, {200, 100}}, {items, {200, 100}}])
      assert bytes == Vole.pdf([{items, {200, 100}}, {items, {200, 100}}])
      assert length(String.split(bytes, kind)) == 2, name
      page = open(bytes)
      # Three on each page, and each has letters that nobody sees.
      assert {length(Regex.scan(~r/3 Tr /, page)), length(Regex.scan(~r/cm \/X\d+ Do Q/, page))} |> then(fn {a, b} -> a == 6 and b >= 6 end)
      # The opacity of the text is that of the whole emoji.
      assert bytes =~ "/ca 0.501961" and page =~ ~r|q /E\d+ gs [-0-9. ]+ cm /X\d+ Do Q|
      # The table of the font has its character.
      assert page =~ "> <D83DDE00>"
    end
    refute Process.whereis(Vole)
  end

  test "blends that a file does not have, a gradient around a point, and one that repeats too often never raise" do
    {below, source} = {glyph(<<2, 0::16, 16384::16>>), glyph(<<2, 2::16, 16384::16>>)}
    # The mode 0 draws nothing, and then the letter shows.
    for mode <- 1..27, do: assert(block(mix(source, mode, below)) =~ "/BBox [-256 ", "the mode #{mode}")
    # Left out where the other one is: a gray mask. This needs no function, which some programs do not read.
    for mode <- [7, 8], do: assert(block(mix(source, mode, below)) =~ "/S /Luminosity")
    for {mode, name} <- [{12, "Screen"}, {24, "Hue"}, {25, "Saturation"}, {26, "Color"}, {27, "Luminosity"}], do: assert(block(mix(source, mode, below)) =~ "/BM /#{name} ")
    stops = <<2::16, 0::16, 0::16, 16384::16, 16384::16, 2::16, 16384::16>>
    assert block(glyph(<<8, 12::24, 0::16, 0::16, 0::16, 32767::16, 0, stops::binary>>)) =~ "/BBox [-256 "
    assert block(glyph(<<4, 16::24, 0::16, 0::16, 1::16, 0::16, 0::16, 1::16, 1, stops::binary>>)) =~ "/PatternType 2"
  end

  test "an emoji with the color of the text is one form for each color, and a wrong one is a letter" do
    paint = glyph(<<2, 0xFFFF::16, 16384::16>>)
    font = painted(paint)
    items = for {color, x} <- [{"ff0000", 10}, {"0000ff", 60}, {"ff0000", 110}], do: {:text, x, 60, 32, color, "\u2588", font: font}
    assert length(String.split(page(items), "/BBox [-256 ")) == 3
    # It is a part of itself. And one that is 40 times as large as the text.
    for wrong <- [<<11, Font.gid(Font.load!(@font), 0x2588)::16>>, <<18, 12::24, 32767::16, 32767::16, 0::32, 0::16, 18, 12::24, 32767::16, 32767::16, 0::32, 0::16, 18, 12::24, 32767::16, 32767::16, 0::32, 0::16, 18, 12::24, 32767::16, 32767::16, 0::32, 0::16, 18, 12::24, 32767::16, 32767::16, 0::32, 0::16, 18, 12::24, 32767::16, 32767::16, 0::32, 0::16, glyph(<<2, 0::16, 16384::16>>)::binary>>] do
      log = ExUnit.CaptureLog.capture_log(fn -> send(self(), block(wrong)) end)
      assert_received bytes when is_binary(bytes)
      assert log =~ "left out"
      refute bytes =~ "/BBox [-256 "
      assert open(bytes) =~ "0 0 0 rg BT"
    end
  end

  test "the clear pixels of an image have the color beside them, so its edge is not dark" do
    # The picture has clear corners, and its colors are bright there.
    bytes = page([{:text, 10, 60, 32, @black, @emoji, font: emoji("pictures")}])
    [{at, _}] = Regex.run(~r|/ColorSpace /DeviceRGB /Interpolate true /SMask.*?stream\n\K|s, bytes, return: :index)
    <<r, g, _, _::binary>> = unpack(binary_part(bytes, at, byte_size(bytes) - at))
    assert r > 150 and g > 80
  end

  test "a clear pixel gets the color of the nearest one, and the lowest number of two" do
    :rand.seed(:exsss, {1, 2, 3})
    for {w, h} <- [{1, 1}, {1, 6}, {6, 1}, {9, 7}], clear <- 0..10, colors <- [1, 200] do
      pixels = for i <- 0..(w * h - 1), do: {rem(i, w), div(i, w), :rand.uniform(colors), if(:rand.uniform(10) <= clear, do: 0, else: 255)}
      bytes = for {_, _, c, a} <- pixels, into: <<>>, do: if(a == 0, do: <<0::32>>, else: <<c, 7, c, a>>)
      shown = for {x, y, c, 255} <- pixels, do: {x, y, c}
      nearest = for {x, y, _, _} <- pixels, into: <<>> do
        if shown == [], do: <<0::24>>, else: (with {_, c} <- shown |> Enum.map(fn {u, v, c} -> {abs(u - x) + abs(v - y), c} end) |> Enum.min(), do: <<c, 7, c>>)
      end
      assert Vole.Pdf.bleed(bytes, w) == nearest
    end
  end

  test "an emoji in the text of cut: looks at the characters of that text, on the card and in a file" do
    # The font has an outline for its emoji, so U+FE0E takes the color away. In the text it stands where the letter of `cut:` would be.
    font = painted(glyph(<<2, 0::16, 16384::16>>))
    kinds = fn text, cut ->
      layout = Vole.Text.layout(text, font: font, size: 20, width: 30, rows: 1, cut: cut)
      {runs, _, _} = Vole.Letters.text(layout, 0)
      {row, _} = Vole.Letters.row(layout, 0, nil, {0, 0, 0, 1}, {}, %Vole.Letters{})
      {Enum.count(runs, &(elem(&1, 0) == :emoji)), length(row.emoji)}
    end
    assert kinds.("\u2588\uFE0E\u2588\uFE0E\u2588", "\u2588") == {1, 1}
    assert kinds.("\u2588\u2588\u2588", "\u2588\uFE0E") == {0, 0}
  end

  test "COLR 0 and sbix: two forms of an emoji" do
    font = colored(glyph(<<2, 0::16, 16384::16>>))
    {g, dot} = {Font.gid(font, 0x2588), Font.gid(font, ?.)}
    layers = &Vole.Text.Runs.own(put_in(font.tables["COLR"], &1))
    bytes = page([{:text, 10, 60, 32, @black, "\u2588", font: layers.(<<0::16, 1::16, 14::32, 20::32, 2::16, g::16, 0::16, 2::16, g::16, 0::16, dot::16, 1::16>>)}])
    # The first color of the palette is red, and the second one green.
    assert open(bytes) =~ ~r/1 0 0 rg .*0 1 0 rg /s
    png = Vole.Png.pack(1, <<9, 8, 7, 255>>)
    one = <<0::32, "png ", png::binary>>
    from = 4 + 4 * (font.glyphs + 1)
    strike = <<20::16, 72::16, :binary.copy(<<from::32>>, g + 1)::binary, :binary.copy(<<from + byte_size(one)::32>>, font.glyphs - g)::binary, one::binary>>
    tables = font.tables |> Map.drop(["COLR", "CPAL"]) |> Map.put("sbix", <<1::16, 1::16, 1::32, 12::32, strike::binary>>)
    bytes = page([{:text, 10, 60, 32, @black, "\u2588", font: Vole.Text.Runs.own(%{font | tables: tables})}])
    assert bytes =~ "/Subtype /Image /Width 1 /Height 1" and open(bytes) =~ <<9, 8, 7>>
  end

  test "emoji that need too much time or memory are letters" do
    # Each one is 3,000 layers of a letter.
    font = colored(glyph(<<2, 0::16, 16384::16>>))
    all = for ch <- ?a..?z, do: Font.gid(font, ch)
    layers = for _ <- 1..3000, into: <<>>, do: <<hd(all)::16, 0::16>>
    font = Vole.Text.Runs.own(put_in(font.tables["COLR"], <<0::16, 26::16, 14::32, 14 + 26 * 6::32, 3000::16, for(g <- Enum.sort(all), into: <<>>, do: <<g::16, 0::16, 3000::16>>)::binary, layers::binary>>))
    kinds = fn limits ->
      log = ExUnit.CaptureLog.capture_log(fn ->
        send(self(), Vole.Pages.file(fn -> Vole.Pages.calls([{:text, 5, 50, 12, @black, List.to_string(Enum.to_list(?a..?z)), font: font}], {400, 100}) end, limits))
      end)
      assert_received calls
      {Enum.count(calls, &(elem(&1, 0) == :part)), log}
    end
    {us, {count, log}} = :timer.tc(fn -> kinds.(%{late: 150}) end)
    assert count < 26 and log =~ "too much memory or time" and us < 4_000_000, "#{count} in #{us} us: #{log}"
    {count, log} = kinds.(%{room: 30_000_000})
    assert count in 1..25 and log =~ "too much memory or time", "#{count}: #{log}"
    {0, log} = kinds.(%{slow: 0})
    assert log =~ "takes too long"
    # An SVG reads a letter two times, and both count. A quick machine can need 0 of its ticks for one, so the limit is below that.
    for read <- [&Vole.Pages.letter(&1, 5), &Vole.Pages.outline(&1, 20, 5)], do: assert_raise(ArgumentError, ~r/too much time/, fn -> Vole.Pages.file(fn -> read.(hd(font.faces)) end, %{most: -1}) end)
  end
end
