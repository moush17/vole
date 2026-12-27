# The layout of a text with the font of the tests: rows, carets, steps, boxes, styles, and the runs before the shaping.
Code.ensure_loaded?(Vole.Test.Fonts) || Code.require_file("support/fonts.ex", __DIR__)
defmodule Vole.TextTest do
  use ExUnit.Case
  import ExUnit.CaptureLog
  alias Vole.{Font, Test.Fonts, Text, Text.Runs, Text.Shape}

  @file_name Path.join(__DIR__, "fonts/DejaVuSans.ttf")
  setup_all do
    %{font: Text.font!(@file_name)}
  end

  # Letters with marks, ligatures, both directions, numbers, spaces of all kinds and characters with no picture.
  @words ~w|a office Vole i\u0301\u0316 ff\u0301i e\u0308 (x) don't 12 3,5 -7% foo-bar https://a.b/c שלום אבג ש\u05C1\u05B8ל (אב) سلام لا بَيْت ۱۲۳ ١٢ п\u0301ривет Ωμέγα ,| ++
    ["\t", "\u200B", "\u200D", "\u00A0", "  ", " ", " ", " ", " ", " ", "\u200F", "\u2067אב c\u2069", "\u202Eabc\u202C", String.duplicate("long", 12), String.duplicate("אבגד", 9)]
  @plain ~w(a office Vole i\u0301\u0316 ff\u0301i e\u0308 don't 12 foo-bar привет Ωμέγα) ++ [" ", " ", " ", String.duplicate("long", 12)]
  defp mixed(n) do
    :rand.seed(:exsss, {7, 7, n})
    words = if rem(n, 5) == 0, do: @plain, else: @words
    Enum.map_join(1..:rand.uniform(24), fn _ -> Enum.random(words) end) <> if(rem(n, 7) == 0, do: "\r\n\nabc אב", else: "")
  end
  defp walk(layout, place, way, out) do
    case Text.step(layout, place, way) do
      end_ when end_ in [:start, :end] -> {end_, Enum.reverse(out)}
      {byte, _} = next when length(out) < 5000 -> walk(layout, next, way, [byte | out])
    end
  end
  defp close?({x1, y1, _, _}, {x2, y2, _, _}), do: abs(x1 - x2) < 0.01 and y1 == y2

  test "300 texts: each caret is found again, steps meet each place one time, boxes cover the rows, and no row is too wide", %{font: font} do
    for n <- 1..300 do
      text = mixed(n)
      :rand.seed(:exsss, {1, 2, n})
      width = Enum.random([nil, 5, 60, 150, 400])
      direction = Enum.random([:auto, :ltr, :rtl])
      layout = Text.layout(text, font: font, size: Enum.random([9, 16.5, 40]), width: width, direction: direction, align: Enum.random([:start, :center, :end, :left]))
      label = inspect({n, text, width, direction}, binaries: :as_strings)
      places = Runs.borders(text)

      for byte <- places, side <- [:before, :after] do
        {x, y, _, _} = caret = Text.caret(layout, byte, side)
        found = Text.at(layout, {x, y})
        assert close?(caret, Text.caret(layout, elem(found, 0), elem(found, 1))), "#{label}: #{byte} #{side} #{inspect(caret)} gives #{inspect(found)}"
        if rem(n, 35) in [5, 10, 15, 20, 25, 30] and direction != :rtl, do: assert(elem(found, 0) == byte, "#{label}: #{byte} #{side} gives #{inspect(found)}")
      end

      {ahead, behind} = if layout.direction == :ltr, do: {:right, :left}, else: {:left, :right}
      assert {:end, there} = walk(layout, {0, :before}, ahead, [0])
      assert Enum.sort(there) == places, "#{label}: too many #{inspect(there -- places)}, missing #{inspect(places -- there)}"
      assert {:start, back} = walk(layout, {byte_size(text), :after}, behind, [byte_size(text)])
      assert back == Enum.reverse(there), "#{label}: #{inspect(there)} and back #{inspect(back)}"

      rows = Text.rows(layout)
      boxes = Text.boxes(layout, 0, byte_size(text))
      assert Enum.uniq(for {_, y, _, _} <- boxes, do: y) == for({_, _, y, _, _, _} <- rows, do: y)
      for {from, to, y, height, _, wide} <- rows do
        assert Enum.all?(for({_, ^y, _, h} <- boxes, do: h == height))
        assert Enum.sum(for {_, ^y, w, _} <- boxes, do: w) >= wide - 0.01
        cluster = text |> binary_part(from, to - from) |> String.trim_trailing() |> Runs.borders() |> length()
        assert width == nil or wide <= width + 0.01 or cluster <= 2, "#{label}: the row #{from} to #{to} has the width #{wide}"
      end
      assert Enum.map(rows, &elem(&1, 0)) ++ [byte_size(text)] == [0 | Enum.map(rows, &elem(&1, 1))], label
    end
  end

  test "a line from its words has the glyphs of the whole line", %{font: font} do
    f = Font.load!(@file_name)
    for {text, script, direction} <- [{"The office of AVATAR, fi ffl To. We", :Latn, :ltr}, {"سلام لا بَيْت و", :Arab, :rtl}, {"שלום ש\u05C1\u05B8ל אב", :Hebr, :rtl}] do
      whole = f |> Shape.plan(script, direction) |> Shape.shape(String.to_charlist(text))
      [{_, _, _, _, _, _, _, glyphs}] = elem(Text.layout(text, font: font).rows, 0).parts
      offsets = text |> String.to_charlist() |> Enum.scan(0, &(byte_size(<<&1::utf8>>) + &2)) |> then(&[0 | &1])
      assert for(<<g::16, c::16, w::16, x::16-signed, y::16-signed <- glyphs>>, do: {g, c, w, x, y}) == for({g, c, w, x, y} <- whole, do: {g, Enum.at(offsets, c), w, x, y})
    end
  end

  test "ten texts and their runs", %{font: font} do
    cut = fn text, direction ->
      {runs, []} = Runs.cut(text, 0, byte_size(text), direction, [{0, byte_size(text), {font, 16, []}}], nil)
      for {from, to, level, script, _, _} <- runs, do: {binary_part(text, from, to - from), level, script}
    end
    assert cut.("abc, 12", :ltr) == [{"abc, 12", 0, :Latn}]
    assert cut.("12 abc", :ltr) == [{"12 abc", 0, :Latn}]
    assert cut.("12 + 3", :ltr) == [{"12 + 3", 0, :Zyyy}]
    assert cut.("abc где", :ltr) == [{"abc ", 0, :Latn}, {"где", 0, :Cyrl}]
    # The closing bracket goes with its partner.
    assert cut.("abc (где) x", :ltr) == [{"abc (", 0, :Latn}, {"где", 0, :Cyrl}, {") x", 0, :Latn}]
    assert cut.("abc אבג.", :ltr) == [{"abc ", 0, :Latn}, {"אבג", 1, :Hebr}, {".", 0, :Hebr}]
    assert cut.("אב 12 ג", :rtl) == [{"אב ", 1, :Hebr}, {"12", 2, :Hebr}, {" ג", 1, :Hebr}]
    assert cut.("אב abc", :rtl) == [{"אב ", 1, :Hebr}, {"abc", 2, :Latn}]
    # An Arabic comma is of several scripts, and a mark takes the letter before it.
    assert cut.("سلام، abc", :rtl) == [{"سلام، ", 1, :Arab}, {"abc", 2, :Latn}]
    assert cut.("п\u0301 α\u0301", :ltr) == [{"п\u0301 ", 0, :Cyrl}, {"α\u0301", 0, :Grek}]
  end

  test "spans: a color cuts no word, a size does, and the later one wins", %{font: font} do
    plain = Text.layout("office and more", font: font, size: 20)
    color = Text.layout("office and more", font: font, size: 20, spans: [{1, 9, color: "ff0000"}, {4, 12, color: "00ff00", line: :under}, {0, 0, size: 90}])
    assert elem(color.rows, 0) == elem(plain.rows, 0)
    assert color.paints == [{1, 4, %{color: "ff0000"}}, {4, 12, %{color: "00ff00", line: :under}}]
    big = Text.layout("office and more", font: font, size: 20, spans: [{7, 10, size: 40}, {8, 9, features: ["tnum"]}])
    assert for({_, _, from, to, _, _, size, _} <- elem(big.rows, 0).parts, do: {from, to, size}) == [{0, 7, 20}, {7, 8, 40}, {8, 9, 40}, {9, 10, 40}, {10, 15, 20}]
    assert_in_delta elem(Text.size(big), 1), 2 * elem(Text.size(plain), 1), 0.01
    # The place of a caret inside of a ligature.
    x = for b <- 0..4, do: elem(Text.caret(plain, b), 0)
    assert x == Enum.uniq(x) and x == Enum.sort(x)
  end

  test "rows, line ends, tabs and the end that does not fit", %{font: font} do
    layout = &Text.layout(&1, [font: font, size: 20] ++ &2)
    assert [{0, 0, +0.0, h, base, +0.0}] = Text.rows(layout.("", []))
    assert h > base and base > 0
    assert for({from, to, _, _, _, _} <- Text.rows(layout.("a\r\nb\n\u2028", [])), do: {from, to}) == [{0, 3}, {3, 5}, {5, 8}, {8, 8}]
    assert for({_, _, y, h, _, _} <- Text.rows(layout.("a\nb", line: 30)), do: {y, h}) == [{0.0, 30}, {30.0, 30}]
    space = elem(Text.size(layout.(" ", [])), 0)
    for text <- ["\tx", "a\tx", "a \tx"], do: assert_in_delta(elem(Text.caret(layout.(text, tab: 4), byte_size(text) - 1), 0), 4 * space, 0.01)

    text = "one two three internationalization of words"
    short = layout.(text, width: 150, rows: 2, cut: "…")
    assert tuple_size(short.rows) == 2 and Enum.all?(Text.rows(short), &(elem(&1, 5) <= 150))
    points = elem(Text.size(layout.("…", [])), 0)
    assert {_, w, to, to, _, _, _, _} = List.last(elem(short.rows, 1).parts)
    assert_in_delta w, points, 0.01
    assert to < byte_size(text) and Text.step(short, {to, :after}, :right) == :end
    assert Text.caret(short, byte_size(text)) == Text.caret(short, to)
    assert elem(layout.("one", width: 150, rows: 1, cut: "…").rows, 0) == elem(layout.("one", width: 150).rows, 0)
    assert length(elem(layout.("one\ntwo", rows: 1, cut: "…").rows, 0).parts) == 2
    assert Text.step(layout.(text, width: 60, rows: 1), {3, :after}, :right) in [{4, :before}, {4, :after}, :end]
  end

  test "boxes have whole letters, and the empty rows", %{font: font} do
    layout = &Text.layout(&1, font: font)
    for {text, from, to} <- [{"xe\u0301\u0316y", 1, 6}, {"xéy", 1, 3}, {"x👨‍👩‍👧y", 1, 19}, {"אש\u05C1\u05B8ל", 2, 8}] do
      l = layout.(text)
      [{x, y, w, h}] = Text.boxes(l, from, to)
      assert w > 0
      for a <- from..(to - 1), b <- (a + 1)..to, do: assert({text, a, b, Text.boxes(l, a, b)} == {text, a, b, [{x, y, w, h}]})
      # The same byte two times is the place before the letter.
      {start, _, _, _} = Text.caret(l, from)
      for a <- (from + 1)..(to - 1), do: assert([{^start, ^y, +0.0, ^h}] = Text.boxes(l, a, a))
    end
    assert [{_, y, w, h}, {+0.0, h, +0.0, h}] = Text.boxes(layout.("a\n"), 0, 2)
    assert y == 0 and w > 0
    assert [{+0.0, +0.0, +0.0, _}] = Text.boxes(layout.(""), 0, 0)
    assert [_, {_, _, +0.0, _}, _] = Text.boxes(layout.("a\n\nb"), 0, 4)
  end

  test "a space before a character that shows nothing hangs over the end of its row", %{font: font} do
    size = fn text -> elem(Text.size(Text.layout(text, font: font)), 0) end
    for start <- ["abc", "x abc"], c <- ["\u200B", "\u200E", "\u2067", "\u00AD", "\uFEFF"], start == "abc" or c != "\uFEFF" do
      rows = Text.rows(Text.layout(start <> " " <> c <> "def", font: font, width: (size.(start) + size.(start <> " ")) / 2, direction: :ltr))
      assert {c, [{0, to, _, _, _, width}, {to, _, _, _, _, _}]} = {c, rows}
      assert to == byte_size(start) + if(c == "\u200B", do: 4, else: 1)
      assert_in_delta width, size.(start), 0.01
    end
  end

  test "a size cuts no letter in two, and a color does", %{font: font} do
    parts = fn text, spans -> for {_, _, from, to, _, _, size, _} <- elem(Text.layout(text, font: font, spans: spans).rows, 0).parts, do: {from, to, size} end
    assert parts.("e\u0301x", [{0, 1, size: 20}]) == [{0, 3, 20}, {3, 4, 16}]
    assert parts.("e\u0301x", [{1, 3, size: 20}]) == [{0, 4, 16}]
    assert parts.("e\u0301x", [{1, 4, size: 20}]) == [{0, 3, 16}, {3, 4, 20}]
    assert parts.("ae\u0301\u0316x", [{0, 2, size: 20}, {2, 4, size: 30}, {4, 7, size: 40}]) == [{0, 6, 20}, {6, 7, 40}]
    assert Text.layout("e\u0301x", font: font, spans: [{0, 1, color: "ff0000"}]).paints == [{0, 1, %{color: "ff0000"}}]
  end

  test "a font with a line gap below 0 has rows with a height" do
    bytes = File.read!(@file_name)
    # The gap in hhea and in OS/2.
    file = Enum.reduce([{"hhea", 8}, {"OS/2", 72}], bytes, fn {tag, gap}, bytes ->
      {at, 4} = :binary.match(bytes, tag)
      at = :binary.decode_unsigned(binary_part(bytes, at + 8, 4)) + gap
      <<a::binary-size(^at), _::16, z::binary>> = bytes
      <<a::binary, -32768::16, z::binary>>
    end)
    path = Path.join(System.tmp_dir!(), "vole-gap-#{System.unique_integer([:positive])}.ttf")
    File.write!(path, file)
    on_exit(fn -> File.rm!(path) end)
    font = Text.font!(path)
    assert {_, _, -32768} = Runs.face!(hd(font.faces)).heights
    assert [{_, _, _, h, base, _}, {_, _, h, h, _, _}] = Text.rows(Text.layout("a\nb", font: font))
    assert h > base and base > 0
  end

  test "a row can end between two pieces of a long text with no space", %{font: font} do
    # The font has this character, and a line can end on both sides of it. The first piece has 4,095 of them, and 455 rows.
    one = elem(Text.size(Text.layout("☀", font: font)), 0)
    rows = Text.rows(Text.layout(String.duplicate("☀", 5000), font: font, width: 9.5 * one))
    assert Enum.uniq(for {from, to, _, _, _, _} <- rows, do: to - from) == [27, 15]
    # No line ends before a point, also there.
    rows = Text.rows(Text.layout(String.duplicate("☀", 4095) <> "." <> String.duplicate("☀", 99), font: font, width: 9.5 * one))
    refute Enum.any?(rows, &(elem(&1, 0) == 4095 * 3))
  end

  test "the next and the last limit, and the direction" do
    text = "Hi e\u0301, 🇩🇪🇫🇷 don't\nשלום"
    for {unit, all} <- [{:grapheme, Runs.borders(text)}, {:word, [0 | Vole.Text.Unicode.words(text)]}, {:point, Enum.scan([0 | String.codepoints(text)], &(byte_size(&1) + &2))}] do
      for {a, b} <- Enum.zip(all, tl(all)), do: assert({unit, Text.next(text, a, unit), Text.prev(text, b, unit)} == {unit, b, a})
      assert {Text.next(text, byte_size(text), unit), Text.prev(text, 0, unit)} == {byte_size(text), 0}
    end
    assert for(t <- ["", "12", "1 a", "(ש", "\u2067ש\u2069 a", "\u0627"], do: Text.direction(t)) == [:ltr, :ltr, :ltr, :rtl, :ltr, :rtl]
  end

  # The caret goes over a whole syllable, and its box has the sign that stands before the letter. An editor can take one character off with `:point`.
  test "a syllable is one letter for the caret, and its last sign goes alone" do
    font = Text.font!(Path.join(__DIR__, "fonts/NotoSans-syllables.ttf"))
    for {text, places} <- [{"र्किक्षि", [12, 24]}, {"न्त्रिस्तु", [18, 30]}, {"স্তোর্কি", [12, 24]}, {"ന്തിക്രോ", [12, 24]}, {"స్త్రీర్కి", [18, 30]}] do
      layout = Text.layout(text, font: font, size: 100)
      last = List.last(places)
      walk = fn from, way -> from |> Stream.iterate(&Text.step(layout, &1, way)) |> Enum.take_while(&is_tuple/1) |> Enum.map(&elem(&1, 0)) end
      assert {walk.({0, :after}, :right), walk.({last, :before}, :left)} == {[0 | places], [last, hd(places), 0]}
      assert [{+0.0, _, first, _}] = Text.boxes(layout, 0, hd(places))
      assert [{^first, _, second, _}] = Text.boxes(layout, hd(places), last)
      assert_in_delta first + second, layout.width, 0.01
      assert {Text.next(text, 0, :grapheme), Text.prev(text, last, :grapheme), Text.prev(text, last, :point)} == {hd(places), hd(places), last - 3}
    end
  end

  test "no caret stands in what the font joined, in each script with syllables, and no line is cut there" do
    font = Text.font!(Path.join(__DIR__, "fonts/NotoSans-syllables.ttf"))
    for letters <- [~w(र्कि स्तु क्षि न्त्रि), ~w(র্কি স্তো ন্ত্র), ~w(ਸਿੰ ਪ੍ਰੇ), ~w(ર્કિ સ્ત ક્ષિ), ~w(ର୍କି କ୍ଷେ), ~w(கொ க்ஷை), ~w(ర్కి స్త్రీ), ~w(ರ್ಕಿ ಕ್ಷೋ), ~w(ക്രോ ന്തി), ~w(น้ำ ที่), ~w(ນ້ຳ), ~w(ស្ត្រី ក្រោ ធ ម៌), ~w(ကြေ င်္ဂါ န္တုံ့)] do
      letters = letters ++ letters
      {text, places} = {Enum.join(letters), Enum.scan([0 | letters], &(byte_size(&1) + &2))}
      layout = Text.layout(text, font: font, size: 100)
      last = byte_size(text)
      walk = fn from, way -> from |> Stream.iterate(&Text.step(layout, &1, way)) |> Enum.take_while(&is_tuple/1) |> Enum.map(&elem(&1, 0)) end
      assert {text, walk.({0, :after}, :right), walk.({last, :before}, :left)} == {text, places, Enum.reverse(places)}
      assert {text, for({from, to, _, _, _, _} <- Text.letters(layout), do: {from, to})} == {text, Enum.zip(places, tl(places))}
      for {from, to, x, y, width, _} <- Text.letters(layout), byte <- from..(to - 1)//3 do
        assert {^x, ^y, _, :ltr} = Text.caret(layout, byte)
        assert [{^x, ^y, whole, _}] = Text.boxes(layout, byte, byte + 3)
        assert_in_delta whole, width, 0.01
        assert Text.at(layout, {x + width * 0.4, y}) |> elem(0) == from
        assert Text.at(layout, {x + width * 0.6, y}) |> elem(0) == to
      end
      for width <- [5, 100, 180], {from, to, _, _, _, _} <- Text.rows(Text.layout(text, font: font, size: 100, width: width)), do: assert(from in places and to in places, "#{text}: a row from #{from} to #{to}")
    end
  end

  test "the caret stands between the letters that a font joined in a script whose letters stand beside each other" do
    font = Text.font!(Path.join(__DIR__, "fonts/NotoSans-universal.ttf"))
    # The font has one glyph for the first two letters.
    layout = Text.layout("ᠪᠢᠴᠢ", font: font, size: 100)
    [zero, one, two] = for byte <- [0, 3, 6], do: layout |> Text.caret(byte) |> elem(0)
    assert zero < one and one < two
    assert layout |> Text.step({0, :after}, :right) |> elem(0) == 3
    assert [{+0.0, _, width, _}] = Text.boxes(layout, 0, 3)
    assert_in_delta width, one, 0.01
    # The letters of Javanese stand below each other, and those of Tifinagh and Vithkuqi do not.
    assert for(s <- [:Java, :Sinh, :Deva, :Khmr, :Mong, :Nkoo, :Adlm, :Tfng, :Vith, :Latn], do: Shape.syllables?(s)) == [true, true, true, true, false, false, false, false, false, false]
  end

  test "wrong input says what is wrong", %{font: font} do
    assert_raise ArgumentError, "the text is not UTF-8 at byte 2", fn -> Text.layout("ab\xFFcd", font: font) end
    assert_raise ArgumentError, ~r/inside of a character/, fn -> Text.layout("é", font: font, spans: [{1, 2, color: "ff0000"}]) end
    for opts <- [[size: 0], [width: -1], [align: :top], [rows: 0], [spans: [{0, 9, []}]], [spans: [{0, 1, bold: true}]], [features: :no], [cut: 1], [font: 5], [other: 1]], do:
      assert_raise(ArgumentError, fn -> Text.layout("ab", Keyword.merge([font: font], opts)) end)
    layout = Text.layout("ab", font: font)
    assert_raise ArgumentError, fn -> Text.caret(layout, 3) end
    assert_raise ArgumentError, fn -> Text.boxes(layout, 0, 3) end
    assert_raise ArgumentError, fn -> Text.next("é", 1, :point) end
    assert {:error, text} = Text.font("fonts/no such.ttf")
    assert is_binary(text)
    # The font of the tests has no axis.
    assert {:error, _} = Text.font(@file_name, axes: %{"opsz" => 9})
    assert {:ok, _} = Text.font(@file_name, weight: 700)
  end

  defp system(fonts), do: Fonts.system(for {name, chars} <- fonts, do: {name, Fonts.font(name, chars)})

  test "letters that the font does not have come from the next font, then from the system, and else they are missing", %{font: font} do
    {d, _} = system([{"Made One", ~c"永字"}])
    File.write!("#{d}/two.ttf", Vole.Test.Fonts.font("Made Two", ~c"語"))

    text = "a永語ሀ b"
    assert Text.missing(Text.layout("a永", font: font)) == [{1, 4, :indexing}]
    assert {:ok, one} = Text.font("Made One")
    list = Text.font!([@file_name, "Not There", "#{d}/two.ttf"])
    layout = Text.layout(text, font: list)
    assert Text.missing(layout) == [{7, 10, :font}, {7, 11, {:script, :Ethi}}] or Text.missing(layout) == [{7, 10, :font}, {7, 12, {:script, :Ethi}}]
    faces = for {_, _, from, to, _, face, _, _} <- elem(layout.rows, 0).parts, do: {from, to, face}
    assert [{0, 1, first}, {1, 4, second}, {4, 7, third}, {7, _, first} | _] = faces
    assert [first] == font.faces and [second] == one.faces and third == List.last(list.faces)
    assert {:error, _} = Text.font(["Not There", "Not This"])
    assert capture_log(fn -> Text.layout(text, font: list) end) == ""
  end

  test "a font of the system that went away gives its letters to the next one, and comes back", %{font: font} do
    {_, folder} = system([{"Made A", ~c"永"}, {"Made B", ~c"永"}])
    {:ok, %{faces: [b]}} = Text.font("Made B")
    face = fn -> for({_, _, _, _, _, face, _, _} <- elem(Text.layout("永", font: font).rows, 0).parts, do: face) end
    a = {{:file, Path.expand("#{folder}/Made A.ttf"), 0}, %{}}
    bytes = File.read!("#{folder}/Made A.ttf")
    File.rm!("#{folder}/Made A.ttf")
    assert face.() == [b]
    File.write!("#{folder}/Made A.ttf", bytes)
    # The error is kept, but not with no end.
    assert face.() == [b]
    {:error, text, _} = :persistent_term.get({Runs, a})
    :persistent_term.put({Runs, a}, {:error, text, System.monotonic_time(:second)})
    assert face.() == [a]
  end

  # The font of the tests with a rule that makes 60 glyphs of the letter a.
  defp grows do
    a = Font.load!(@file_name).cmap[?a]
    part = <<1::16, 8::16, 1::16, 14::16, 1::16, 1::16, a::16, 60::16>> <> :binary.copy(<<a::16>>, 60)
    path = Path.join(System.tmp_dir!(), "vole-grows-#{System.unique_integer([:positive])}.ttf")
    on_exit(fn -> File.rm(path) end)
    File.write!(path, @file_name |> File.read!() |> Fonts.change(%{"GSUB" => Fonts.rules("ccmp", [{2, 0, [part]}])}))
    Text.font!(path)
  end

  @tag :capture_log
  test "the words of a text share the work that a wrong font can ask for, and a text looks the same in a process that knows its words", %{font: good} do
    font = grows()
    cold = fn text, font -> Task.async(fn -> Text.layout(text, font: font) end) |> Task.await() |> Map.delete(:ref) end
    text = String.duplicate("a ba a ", 5000)
    new = cold.(text, font)
    glyphs = for row <- Tuple.to_list(new.rows), part <- row.parts, reduce: 0, do: (n -> n + div(byte_size(elem(part, 7)), 10))
    # 500,000 for all words together, 5 for each letter and the spaces. Without the limit there are 920,000.
    assert glyphs in 500_000..620_000
    # This process knows a word of it, then all words, then the text with an edit at its start.
    for before <- ["a", "a ba", "ba " <> text], do: Text.layout(before, font: font)
    assert text |> Text.layout(font: font) |> Map.delete(:ref) == new
    assert "a b" <> text |> Text.layout(font: font) |> Map.delete(:ref) == cold.("a b" <> text, font)
    # More words than a process keeps, with a good font.
    many = Enum.map_join(1..11_000, " ", &Integer.to_string/1)
    Text.layout(Enum.map_join(1..3000, " ", &"x#{&1}"), font: good)
    assert many |> Text.layout(font: good) |> Map.delete(:ref) == cold.(many, good)
  end

  test "a short way for plain Latin letters and for a line that fits changes nothing", %{font: font} do
    # The last one needs its places for a line end again, because it does not fit.
    for text <- ["The (quick) brown-fox, 12.5% of \"it\" a/b.", "12 34", "one\ttwo three", "é the end", "a" <> String.duplicate(" word-word", 12)], {width, same} <- [{nil, true}, {5000, true}, {120, false}] do
      made = Text.layout(text, font: font, size: 14, width: width)
      # Another letter at the end takes the long way, and it moves none of these.
      long = Text.layout(text <> "é", font: font, size: 14, width: width)
      if same, do: assert(length(Text.rows(made)) == 1 and Text.boxes(made, 0, byte_size(text)) == Text.boxes(long, 0, byte_size(text)))
      if String.contains?(text, "word-word") and not same, do: assert(length(Text.rows(made)) > 5 and Enum.all?(Text.rows(made), &(elem(&1, 5) <= 120)))
    end
  end

  test "scripts with no table of their own share a plan for each direction" do
    font = grows()
    # The table keeps the first plans, and the tests before this one can fill it.
    for {{Text.Layout, i} = place, _} when is_integer(i) <- :persistent_term.get(), do: :persistent_term.erase(place)
    plans = fn -> for {{Text.Layout, i}, {{face, script, way, _, _}, _, _, _}} when is_integer(i) <- :persistent_term.get(), face == hd(font.faces), do: {script, way} end
    # Armenian, Georgian, Ethiopic, Cherokee and Canadian, then Samaritan and Thaana.
    Text.layout("ա ა ሀ Ꭰ ᐁ ࠀ ހ", font: font)
    assert plans.() != [] and plans.() -- [{:Zyyy, :ltr}, {:Thaa, :rtl}] == []
    # Buginese, Balinese, Batak, Lepcha, Cham, Javanese and Brahmi, then Mandaic, Adlam and Kharoshthi.
    Text.layout("ᨀ ᬅ ᯀ ᰀ ꨀ ꦄ 𑀅 ࡀ 𞤀 𐨀", font: font)
    assert plans.() -- [{:Zyyy, :ltr}, {:Thaa, :rtl}] == []
    for {script, one} <- [Latn: :Latn, Thai: :Thai, Syrc: :Syrc, Ethi: :Zyyy, Samr: :Thaa], do: assert(Shape.same(Font.load!(@file_name), script) == one)
  end

  test "a script of the Universal Shaping Engine shares a plan only with those that have the same one" do
    dejavu = Font.load!(@file_name)
    scripts = Map.keys(Vole.Text.Universal.tags())
    plan = fn f, script, way -> f |> Shape.plan(script, way) |> Map.delete(:script) end
    # N'Ko and Tifinagh have tables in this font. The second one has no GSUB, and Sinhala has places of its own there.
    bare = %{dejavu | tables: dejavu.tables |> Map.delete("GSUB") |> Map.update!("GPOS", &String.replace(&1, "cyrl", "sinh", global: false))}
    for {f, own, keys} <- [{dejavu, :Nkoo, 4}, {bare, :Sinh, 5}] do
      assert Shape.same(f, own) == own
      assert scripts |> Enum.map(&Shape.same(f, &1)) |> Enum.uniq() |> length() == keys
      for script <- scripts, same = Shape.same(f, script), same != script do
        assert same != own and Shape.same(f, same) == same
        assert {script, plan.(f, script, :ltr) == plan.(f, same, :ltr)} == {script, true}
      end
    end
  end
end
